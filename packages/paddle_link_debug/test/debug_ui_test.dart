import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';
import 'package:paddle_link_debug/paddle_link_debug.dart';

final class FakeTransport implements PaddleTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();
  final sent = <String>[];
  int rate = 100;

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Future<void> get disconnected => gone.future;
  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    sent.add(cmd);
    if (cmd.startsWith('rate ')) rate = int.parse(cmd.substring(5));
    final reply = cmd == 'status'
        ? 'cfg rate $rate Hz, spi 1000 kHz, timing precise, acq on, stream on, tx 0 dBm\r\n'
              'pwr hall on, imu on, mag on, nor on (last apply ok), usb no\r\n'
              'rng hall avg 4x range 150 mT, acc 16 g, gyro 2000 dps, odr 208 Hz, fw paddle_bench 0.2\r\n'
              'stats frames 0, late 0\r\n'
        : 'ok\r\n';
    scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList(reply.codeUnits)));
  }

  @override
  Future<Uint8List> readStats() async => Uint8List(52);
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}

void main() {
  testWidgets('live page draws, params change the rate', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final t = FakeTransport();
    final s = PaddleSession(t, deviceName: 'PADDLE-BENCH');
    unawaited(s.start());
    await tester.pumpWidget(MaterialApp(home: PaddleDevicePage(session: s)));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(t.sent, ['status'], reason: s.log.join('|') + (s.lastError ?? ''));
    expect(s.config.hasRanges, isTrue, reason: '${s.log} ${s.busy} ${s.lastError}');
    for (var k = 0; k < 20; k++) {
      t.dataCtl.add(
        PaddlePacket.encode([
          for (var i = 0; i < 5; i++)
            PaddleSample(
              k * 5 + i,
              (k * 5 + i) * 10000,
              Int16List.fromList(List.generate(12, (c) => (1000 * math.sin((k * 5 + i) / 10 + c)).round())),
              0x0F,
            ),
        ]),
      );
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('霍尔'), findsWidgets);
    expect(s.received, 100);
    expect(s.gaps.missing, 0);

    await tester.tap(find.text('参数'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('500 Hz'));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump();
    expect(t.sent, contains('rate 500'));
    expect(s.config.rateHz, 500);

    await tester.tap(find.text('控制台'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('→ rate 500'), findsOneWidget);

    // Landscape on the curve tab: curves only, no app bar.
    await tester.tap(find.text('曲线'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 2.5;
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AppBar), findsNothing);
    expect(find.byTooltip('回到竖屏'), findsOneWidget);
    // More data while landscape (dense: many samples per pixel).
    for (var k = 20; k < 400; k++) {
      t.dataCtl.add(
        PaddlePacket.encode([
          for (var i = 0; i < 5; i++)
            PaddleSample(
              k * 5 + i,
              (k * 5 + i) * 2000,
              Int16List.fromList(List.generate(12, (c) => (1000 * math.sin((k * 5 + i) / 10 + c)).round())),
              0x0F,
            ),
        ]),
      );
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(1080, 2400);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AppBar), findsOneWidget);

    await t.close();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('蓝牙已断开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    s.dispose();
  });

  testWidgets('paddle_node: node panel, calibration and field zero', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final t = NodeTransport();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1A2B');
    unawaited(s.start());
    await tester.pumpWidget(MaterialApp(home: PaddleDevicePage(session: s)));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(s.calibration, isNotNull, reason: s.log.join('|'));
    t.dataCtl.add(
      PaddlePacket.encode([
        PaddleSample(0, 0, Int16List.fromList([2184, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), 0x8F, 17582),
      ], withTemp: true),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('校准输出 bendA'), findsOneWidget);

    await tester.tap(find.text('参数'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('自检正常'), findsOneWidget);
    expect(find.textContaining('第 12 次开机'), findsOneWidget);
    expect(find.textContaining('校准 20261204'), findsOneWidget);
    await tester.tap(find.text('现场取零点'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('确定'));
    for (var k = 0; k < 8; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(t.sent, contains('cal zero'));
    expect(find.text('零点已更新并保存'), findsOneWidget);
    expect(s.calibration!.b0[0], 111);
    expect(find.textContaining('电池 3.92 V'), findsOneWidget);
    final paramsList = find.descendant(of: find.byType(ParamsTab), matching: find.byType(Scrollable)).first;
    expect(find.textContaining('LSM6DSO32'), findsWidgets);
    await tester.scrollUntilVisible(find.text('±32 g'), 300, scrollable: paramsList);
    expect(find.text('±32 g'), findsOneWidget);

    // RGB: red at the default (very dim) level, then brighter, then off.
    await tester.scrollUntilVisible(find.text('RGB 灯'), 300, scrollable: paramsList);
    await tester.tap(find.descendant(of: find.byType(RgbControl), matching: find.text('红')));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(t.sent.last == 'status' ? t.sent[t.sent.length - 2] : t.sent.last, 'rgb 3 0 0');
    await tester.tap(find.descendant(of: find.byType(RgbControl), matching: find.text('中')));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(t.sent, contains('rgb 40 0 0'));
    await tester.tap(find.descendant(of: find.byType(RgbControl), matching: find.text('关')));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(t.sent, contains('rgb off'));
    expect(s.rgb!.isOff, isTrue);

    await tester.pumpWidget(const SizedBox());
    s.dispose();
  });
  testWidgets('hub: forwarded boards on the curve page and the parameter page', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final t = HubTransport();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1188');
    unawaited(s.start());
    await tester.pumpWidget(MaterialApp(home: PaddleDevicePage(session: s)));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(s.isHub, isTrue, reason: s.log.join('|'));
    for (var b = 0; b < 20; b++) {
      final vals = Int16List(16 * 12), flags = Uint8List(16)..fillRange(0, 16, 0x0F);
      for (var i = 0; i < 16; i++) {
        for (var c = 0; c < 12; c++) {
          vals[i * 12 + c] = (1000 * math.sin((b * 16 + i) / 10 + c)).round();
        }
      }
      final seq = b * 16;
      t.remoteCtl.add(Uint8List.fromList([0xB2, 3, seq & 0xFF, seq >> 8, 16, ...PackCodec.encode(vals, flags, 16)]));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.remotes[3]!.received, 320);
    expect(find.text('中枢收到 1 块板'), findsOneWidget);
    await tester.tap(find.text('本板'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('3号 3041').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('PADDLE-NODE-3041（经中枢）'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('参数'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('中枢收到的板子'), findsOneWidget);
    expect(find.text('3号  PADDLE-NODE-3041'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    s.dispose();
  });
}

final class HubTransport implements PaddleHubTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final remoteCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Stream<Uint8List> get remote => remoteCtl.stream;
  @override
  Future<void> get disconnected => gone.future;
  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    final reply = switch (cmd) {
      'status' =>
        'cfg rate 100 Hz, spi 1000 kHz, timing precise, acq on, stream on, tx 0 dBm\r\n'
            'rng hall avg 32x range 150 mT, acc 16 g, gyro 2000 dps, odr 208 Hz, fw paddle_node 0.6.2\r\n'
            'link hub, slots 4, frames 100, rx 90, crcErr 0, nodes 1, fwd off, adv on (auto)\r\n'
            'stats frames 0, late 0\r\n',
      'remote' =>
        'rxinfo 3 PADDLE-NODE-3041 rate 100 hall 150 acc 16 gyro 2000 bat 3920 temp 24.1 status 0x03 '
            'rssi -52 pkts 120 samples 1200 lost 0 dup 0 ooo 0 resync 0 overflow 0 age 20\r\n'
            'remote: 1 node(s) heard\r\n',
      _ => 'ok\r\n',
    };
    scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList(reply.codeUnits)));
  }

  @override
  Future<Uint8List> readStats() async => Uint8List(52);
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}

final class NodeTransport implements PaddleTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();
  final sent = <String>[];
  double b0x = 10;

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Future<void> get disconnected => gone.future;
  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    sent.add(cmd);
    final reply = switch (cmd) {
      'status' =>
        'cfg rate 100 Hz, spi 1000 kHz, timing precise, acq on, stream on, tx 0 dBm\r\n'
            'pwr hall on, imu on, mag on, nor on (last apply ok), usb yes\r\n'
            'rng hall avg 32x range 150 mT, acc 16 g, gyro 2000 dps, odr 208 Hz, fw paddle_node 0.4.0\r\n'
            'hal2 axes xyz, os 1x, os_eff 1x, tc off, xtemp on\r\n'
            'node PADDLE-NODE-1A2B, boots 12, saved no, health ok (imu ok, hall ok), checks 3, bad 0, reinit 0, temp 24.3 C, imu lsm6dso32 (detected)\r\n'
            'bat 3.921 V ~70 %, charging no, usb yes, ntc cell 24.1 C, ntc mag not fitted\r\n'
            'link off, adv on\r\n'
            'cal id 20261204, outputs bendA, unit kg, tref 23.50 C\r\n'
            'stats frames 0, late 0\r\n',
      'cal show' =>
        'active: valid, id 20261204, unit kg\r\n'
            '  m 0 bendA: 0.001 0 0\r\n  m 1 -: 0 0 0\r\n  m 2 -: 0 0 0\r\n'
            '  b0 ${b0x.toStringAsFixed(2)} 0.00 0.00 uT, tc 0 0 0 uT/C, tref 23.50 C\r\n',
      'cal zero' =>
        'zeroing: keep the paddle still for 2 s\r\n'
            'cal zero saved: b0 111.00 0.00 0.00 uT, tref 24.30 C (200 samples)\r\n',
      _ => 'ok\r\n',
    };
    if (cmd == 'cal zero') b0x = 111;
    scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList(reply.codeUnits)));
  }

  @override
  Future<Uint8List> readStats() async => Uint8List(52);
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}
