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
      t.dataCtl.add(PaddlePacket.encode([
        for (var i = 0; i < 5; i++)
          PaddleSample(k * 5 + i, (k * 5 + i) * 10000,
              Int16List.fromList(List.generate(12, (c) => (1000 * math.sin((k * 5 + i) / 10 + c)).round())), 0x0F),
      ]));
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
      t.dataCtl.add(PaddlePacket.encode([
        for (var i = 0; i < 5; i++)
          PaddleSample(k * 5 + i, (k * 5 + i) * 2000,
              Int16List.fromList(List.generate(12, (c) => (1000 * math.sin((k * 5 + i) / 10 + c)).round())), 0x0F),
      ]));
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
}
