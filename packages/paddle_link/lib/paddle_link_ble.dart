/// BLE side of paddle_link on universal_ble (BSD-3-Clause): [PaddleLink] to
/// find and connect boards, [PaddleBleTransport] underneath it.
library;

import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:universal_ble/universal_ble.dart';
import 'src/hub.dart';
import 'src/node.dart';
import 'src/session.dart';
import 'src/transport.dart';

export 'package:universal_ble/universal_ble.dart' show BleDevice;

/// The board answered but runs neither paddle_bench nor paddle_node (e.g. paddle_tdma_lab,
/// which has only the text console and no sensor stream).
final class PaddleWrongFirmwareException implements Exception {
  final bool hasConsole;
  const PaddleWrongFirmwareException({required this.hasConsole});
  @override
  String toString() => hasConsole
      ? '这块板子运行的既不是 paddle_bench 也不是 paddle_node（多半是 TDMA 实验固件 paddle_tdma_lab），它不发送传感器数据，'
            '所以没有曲线可看。请给它刷 paddle_bench 或 paddle_node，刷好后蓝牙名会变成 PADDLE-BENCH 或 PADDLE-NODE-xxxx。'
      : '这块板子上没有桨板数据服务，请给它刷 paddle_bench 或 paddle_node 固件。';
}

/// A board seen while scanning.
final class PaddleBoard {
  final String id, name;
  final int? rssi;
  final PaddleBoardKind kind;
  const PaddleBoard({required this.id, required this.name, required this.kind, this.rssi});
}

/// Entry point for apps: scan, then connect to get a started [PaddleSession].
///
/// ```dart
/// await PaddleLink.requestPermissions();
/// final board = await PaddleLink.scan().firstWhere((b) => b.kind == PaddleBoardKind.node);
/// final session = await PaddleLink.connect(board);
/// session.readings.listen((r) => print('${r.tSeconds} ${r.outputs}'));
/// ...
/// await session.disconnect();
/// session.dispose();
/// ```
abstract final class PaddleLink {
  static Future<void> requestPermissions() => PaddleBleTransport.requestPermissions();

  /// Boards nearby (each once), until [timeout].
  static Stream<PaddleBoard> scan({Duration timeout = const Duration(seconds: 10)}) =>
      PaddleBleTransport.scan(timeout: timeout).map(
        (d) => PaddleBoard(
          id: d.deviceId,
          name: d.name ?? d.deviceId,
          rssi: d.rssi,
          kind: PaddleBoardKind.fromName(d.name),
        ),
      );

  /// Connects and reads the board's parameters (and calibration on
  /// paddle_node). Throws [PaddleWrongFirmwareException] for boards without
  /// the sensor stream.
  static Future<PaddleSession> connect(PaddleBoard board) => connectId(board.id, name: board.name);

  static Future<PaddleSession> connectId(String id, {String? name}) async {
    final t = await PaddleBleTransport.connect(id);
    final s = PaddleSession(t, deviceName: name ?? id);
    try {
      await s.start();
    } catch (_) {
      await s.disconnect();
      s.dispose();
      rethrow;
    }
    return s;
  }
}

final class PaddleBleTransport implements PaddleHubTransport {
  final String deviceId;
  final int mtu;
  final _gone = Completer<void>();
  late final Stream<Uint8List> _console = UniversalBle.characteristicValueStream(
    deviceId,
    PaddleGatt.nusTx,
  ).asBroadcastStream();
  late final Stream<Uint8List> _data = UniversalBle.characteristicValueStream(
    deviceId,
    PaddleGatt.data,
  ).asBroadcastStream();
  late final Stream<Uint8List> _remote = UniversalBle.characteristicValueStream(
    deviceId,
    PaddleGattHub.remote,
  ).asBroadcastStream();
  bool _hasRemote = false;
  StreamSubscription<bool>? _conn;
  PaddleBleTransport._(this.deviceId, this.mtu);

  static Future<void> requestPermissions() => UniversalBle.requestPermissions();

  /// Services the browser must be told about up front (Web Bluetooth only
  /// lets a page use services named when the device was picked).
  static final webOptions = PlatformConfig(
    web: WebOptions(optionalServices: [PaddleGatt.service, PaddleGatt.nusService]),
  );

  /// Web: opens the browser's device chooser (must run from a click) for
  /// boards named PADDLE-* or advertising the paddle service; null when the
  /// person cancels.
  static Future<BleDevice?> pick() async {
    final got = Completer<BleDevice?>();
    final sub = UniversalBle.scanStream.listen((d) {
      if (!got.isCompleted) got.complete(d);
    });
    try {
      await UniversalBle.startScan(
        scanFilter: ScanFilter(withNamePrefix: [PaddleGatt.namePrefix], withServices: [PaddleGatt.service]),
        platformConfig: webOptions,
      );
      return await got.future.timeout(const Duration(seconds: 2), onTimeout: () => null);
    } catch (e) {
      final m = '$e';
      if (m.contains('cancel') || m.contains('NotFoundError')) return null;
      rethrow;
    } finally {
      await sub.cancel();
    }
  }

  /// Scans for boards advertising the paddle service (name PADDLE-*).
  static Stream<BleDevice> scan({Duration timeout = const Duration(seconds: 10)}) async* {
    final seen = <String>{};
    final results = StreamController<BleDevice>();
    final sub = UniversalBle.scanStream.listen((d) {
      final name = d.name ?? '';
      final hasService = d.services.map((s) => s.toLowerCase()).contains(PaddleGatt.service);
      if ((name.startsWith(PaddleGatt.namePrefix) || hasService) && seen.add(d.deviceId)) {
        results.add(d);
      }
    });
    // No service filter: the 128-bit UUID is in the advertisement but the name
    // only in the scan response, and some phones filter before merging them.
    await UniversalBle.startScan();
    final timer = Timer(timeout, () => results.close());
    try {
      yield* results.stream;
    } finally {
      timer.cancel();
      await sub.cancel();
      await UniversalBle.stopScan();
    }
  }

  /// Connects, asks for a large MTU (the board then asks for a 15 ms interval) and
  /// subscribes to the console and data characteristics.
  static Future<PaddleBleTransport> connect(String deviceId, {Duration timeout = const Duration(seconds: 20)}) async {
    await UniversalBle.connect(deviceId, timeout: timeout);
    try {
      final discovered = await UniversalBle.discoverServices(deviceId);
      final services = discovered.map((s) => s.uuid.toLowerCase()).toSet();
      final hasRemote = discovered.any(
        (s) =>
            s.uuid.toLowerCase() == PaddleGatt.service &&
            s.characteristics.any((c) => c.uuid.toLowerCase() == PaddleGattHub.remote),
      );
      if (!services.contains(PaddleGatt.service)) {
        throw PaddleWrongFirmwareException(hasConsole: services.contains(PaddleGatt.nusService));
      }
      var mtu = 23;
      if (kIsWeb) {
        mtu = 247; // the browser negotiates on its own and cannot be asked
      } else {
        try {
          mtu = await UniversalBle.requestMtu(deviceId, 247);
        } catch (_) {
          /* iOS negotiates on its own */
        }
      }
      final t = PaddleBleTransport._(deviceId, mtu);
      t._console.listen((_) {});
      t._data.listen((_) {});
      t._hasRemote = hasRemote;
      await UniversalBle.subscribeNotifications(deviceId, PaddleGatt.nusService, PaddleGatt.nusTx);
      await UniversalBle.subscribeNotifications(deviceId, PaddleGatt.service, PaddleGatt.data);
      if (hasRemote) {
        t._remote.listen((_) {});
        try {
          await UniversalBle.subscribeNotifications(deviceId, PaddleGatt.service, PaddleGattHub.remote);
        } catch (_) {
          t._hasRemote = false; // the hub stream is optional
        }
      }
      t._conn = UniversalBle.connectionStream(deviceId).listen((up) {
        if (!up && !t._gone.isCompleted) t._gone.complete();
      });
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return t;
    } catch (_) {
      await UniversalBle.disconnect(deviceId);
      rethrow;
    }
  }

  @override
  Stream<Uint8List> get console => _console;
  @override
  Stream<Uint8List> get data => _data;
  @override
  Stream<Uint8List> get remote => _hasRemote ? _remote : const Stream.empty();
  @override
  Future<void> get disconnected => _gone.future;

  @override
  Future<void> writeConsole(Uint8List bytes) async {
    for (var i = 0; i < bytes.length; i += 20) {
      final end = i + 20 < bytes.length ? i + 20 : bytes.length;
      await UniversalBle.write(deviceId, PaddleGatt.nusService, PaddleGatt.nusRx, Uint8List.sublistView(bytes, i, end));
    }
  }

  @override
  Future<Uint8List> readStats() => UniversalBle.read(deviceId, PaddleGatt.service, PaddleGatt.stats);

  @override
  Future<void> close() async {
    await _conn?.cancel();
    await UniversalBle.disconnect(deviceId);
    if (!_gone.isCompleted) _gone.complete();
  }
}
