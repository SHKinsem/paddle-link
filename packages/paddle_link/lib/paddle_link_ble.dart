/// BLE adapter for [PaddleTransport] on universal_ble (BSD-3-Clause).
library;

import 'dart:async';
import 'dart:typed_data';
import 'package:universal_ble/universal_ble.dart';
import 'src/transport.dart';

export 'package:universal_ble/universal_ble.dart' show BleDevice;

/// The board answered but does not run paddle_bench (e.g. paddle_tdma_lab,
/// which has only the text console and no sensor stream).
final class PaddleWrongFirmwareException implements Exception {
  final bool hasConsole;
  const PaddleWrongFirmwareException({required this.hasConsole});
  @override
  String toString() => hasConsole
      ? '这块板子运行的不是 paddle_bench（多半是 TDMA 实验固件 paddle_tdma_lab），它不发送传感器数据，'
          '所以没有曲线可看。请给它刷 paddle_bench，刷好后蓝牙名会变成 PADDLE-BENCH。'
      : '这块板子上没有 paddle_bench 的数据服务，请给它刷 paddle_bench 固件。';
}

final class PaddleBleTransport implements PaddleTransport {
  final String deviceId;
  final int mtu;
  final _gone = Completer<void>();
  late final Stream<Uint8List> _console =
      UniversalBle.characteristicValueStream(deviceId, PaddleGatt.nusTx).asBroadcastStream();
  late final Stream<Uint8List> _data =
      UniversalBle.characteristicValueStream(deviceId, PaddleGatt.data).asBroadcastStream();
  StreamSubscription<bool>? _conn;
  PaddleBleTransport._(this.deviceId, this.mtu);

  static Future<void> requestPermissions() => UniversalBle.requestPermissions();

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
  static Future<PaddleBleTransport> connect(String deviceId,
      {Duration timeout = const Duration(seconds: 20)}) async {
    await UniversalBle.connect(deviceId, timeout: timeout);
    try {
      final services = (await UniversalBle.discoverServices(deviceId)).map((s) => s.uuid.toLowerCase()).toSet();
      if (!services.contains(PaddleGatt.service)) {
        throw PaddleWrongFirmwareException(hasConsole: services.contains(PaddleGatt.nusService));
      }
      var mtu = 23;
      try {
        mtu = await UniversalBle.requestMtu(deviceId, 247);
      } catch (_) {/* iOS negotiates on its own */}
      final t = PaddleBleTransport._(deviceId, mtu);
      t._console.listen((_) {});
      t._data.listen((_) {});
      await UniversalBle.subscribeNotifications(deviceId, PaddleGatt.nusService, PaddleGatt.nusTx);
      await UniversalBle.subscribeNotifications(deviceId, PaddleGatt.service, PaddleGatt.data);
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
  Future<void> get disconnected => _gone.future;

  @override
  Future<void> writeConsole(Uint8List bytes) async {
    for (var i = 0; i < bytes.length; i += 20) {
      final end = i + 20 < bytes.length ? i + 20 : bytes.length;
      await UniversalBle.write(deviceId, PaddleGatt.nusService, PaddleGatt.nusRx,
          Uint8List.sublistView(bytes, i, end));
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
