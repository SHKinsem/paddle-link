import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';
import 'package:paddle_link_debug/paddle_link_debug.dart';

void main() {
  test('demo hub blocks decode back to what was encoded', () {
    final s = [
      for (var k = 0; k < 16; k++)
        (
          Int16List.fromList([for (var c = 0; c < 12; c++) (k * k * 37 * (c + 1) - 20000 * (c % 3)).toSigned(16)]),
          k == 9 ? 0x81 : 0x0F,
        ),
    ];
    s[15].$1[0] = -32768;
    final d = HubPacket.decode(PaddleDemoTransport.encodeRemoteBlock(4, 0xFFF8, s));
    for (var i = 0; i < s.length; i++) {
      expect(d[i].raw.toList(), s[i].$1.toList());
      expect(d[i].flags, s[i].$2);
      expect(d[i].seq, (0xFFF8 + i) & 0xFFFF);
      expect(d[i].slot, 4);
    }
  });

  testWidgets('demo board in a laptop-sized window: tabs, hub boards, board picker', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late PaddleSession s;
    await tester.runAsync(() async {
      // Real timers: the demo streams from a periodic timer.
      s = PaddleSession(PaddleDemoTransport(), deviceName: PaddleDemoTransport.name);
      await s.start();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await s.refreshRemotes();
    });
    expect(s.kind, PaddleBoardKind.node);
    expect(s.link?.role, 'hub');
    expect(s.received, greaterThan(10));
    expect(s.remotes.length, 2);
    expect(s.remotes[0]!.name, 'PADDLE-NODE-A101');
    expect(s.remoteBadPackets, 0);
    await tester.pumpWidget(MaterialApp(home: PaddleDevicePage(session: s)));
    await tester.pump();
    // A wide window keeps the tabbed layout (no phone landscape mode).
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('本板'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await s.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    s.dispose();
  });
}
