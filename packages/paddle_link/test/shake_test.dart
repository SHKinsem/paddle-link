import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';

void main() {
  group('ShakeFit', () {
    test('recovers KA and KW from a simulated shake', () {
      final rng = math.Random(3);
      double noise(double sd) => sd * (rng.nextDouble() + rng.nextDouble() + rng.nextDouble() - 1.5) * 2;
      const ka = [30.0, 5, 0, 10, 120, -8, 0, 40, 60];
      const kw = [0.0, 0, 0.1, -0.1, 0, 0, -0.5, 0, 0];
      final data = <ShakeSample>[];
      List<double>? gPrev;
      for (var i = 0; i < 3000; i++) {
        final t = i / 100;
        final a = [2 * math.sin(2 * math.pi * 1.3 * t), 1.5 * math.cos(2 * math.pi * 0.9 * t), 1 + math.sin(2 * math.pi * 2.1 * t)];
        final g = [300 * math.sin(2 * math.pi * 0.7 * t), 200 * math.cos(2 * math.pi * 1.1 * t), 400 * math.sin(2 * math.pi * 0.5 * t + 1)];
        final dw = gPrev == null ? [0.0, 0, 0] : [for (var j = 0; j < 3; j++) (g[j] - gPrev[j]) * math.pi / 180 * 100];
        gPrev = g;
        final b = [
          for (var r = 0; r < 3; r++)
            [1000.0, -20000, -115000][r] +
                [for (var j = 0; j < 3; j++) ka[3 * r + j] * a[j] + kw[3 * r + j] * dw[j]].reduce((x, y) => x + y) +
                5 * t + // slow drift, removed by the high-pass
                noise(10),
        ];
        data.add(ShakeSample(t, b, a, g));
      }
      final r = ShakeFit.fit(data);
      for (var i = 0; i < 9; i++) {
        expect(r.ka[i], closeTo(ka[i], 1.5), reason: 'ka[$i]');
        expect(r.kw[i], closeTo(kw[i], 0.1), reason: 'kw[$i]');
      }
      expect(r.removed[1], greaterThan(0.8));
      expect(r.enoughMotion, isTrue);
    });

    test('refuses a capture too short to cross-check', () {
      final data = [
        for (var i = 0; i < 280; i++) ShakeSample(i / 100, [math.sin(i / 7) * 50, 0, 0], [math.sin(i / 7), 0, 1], [0, 0, 0]),
      ];
      expect(() => ShakeFit.fit(data), throwsArgumentError);
    });

    test('leaves out samples around gyro saturation', () {
      final data = [
        for (var i = 0; i < 1000; i++)
          ShakeSample(i / 100, [math.sin(i / 7) * 50, 0, 0], [math.sin(i / 7), 0, 1], [0, 0, 0], gyroSaturated: i == 500),
      ];
      final r = ShakeFit.fit(data);
      expect(r.leftOut, 11);
      expect(r.ka[0], closeTo(50, 0.5));
    });
  });

  test('AngularAccel: per-axis difference, zero for a saturated axis', () {
    const k = Scales(gyroFsDps: 2000);
    PaddleSample s(int t, List<int> g) =>
        PaddleSample(0, t, Int16List.fromList([0, 0, 0, 0, 0, 0, ...g, 0, 0, 0]), 0x0F);
    final d = AngularAccel();
    expect(d.next(s(0, [0, 0, 0]), 0, k), [0, 0, 0]);
    final w = d.next(s(10000, [100, 32767, -100]), 10000, k);
    expect(w[0], closeTo(100 * k.gyro * math.pi / 180 / 0.01, 1e-9));
    expect(w[1], 0);
    expect(w[2], closeTo(-w[0], 1e-9));
  });

  group('PaddleCalibration shake terms', () {
    const show = [
      'active: valid, id 7, unit kg',
      '  m 0 bend: 0.001 0 0',
      '  m 1 -: 0 0 0',
      '  m 2 -: 0 0 0',
      '  b0 1.00 2.00 3.00 uT, tc 0 0 0 uT/C, tref 25.00 C',
      '  acck 0: 31.4 -0.78 -0.31',
      '  acck 1: 1.1 -26.9 20.8',
      '  acck 2: 6.82 -79.2 99.9',
      '  dwk 0: -0.01 -0.04 0.13',
      '  dwk 1: -0.12 0 0',
      '  dwk 2: -0.55 0.02 0.04',
      '  aref 0 1 0 g',
      'edit (unsaved, "cal save" to keep): not saved, id 0, unit -',
      '  m 0 x: 9 9 9',
    ];

    test('parses acck/dwk/aref after b0 and ignores the edit block', () {
      final c = PaddleCalibration.parseShow(show)!;
      expect(c.hasShake, isTrue);
      expect(c.ka[7], -79.2);
      expect(c.kw[6], -0.55);
      expect(c.aref, [0, 1, 0]);
      expect(c.m[0], 0.001);
    });

    test('older firmware (no shake lines) parses as before', () {
      final c = PaddleCalibration.parseShow(show.take(5))!;
      expect(c.hasShake, isFalse);
      expect(c.aref, [0, 0, 0]);
    });

    test('compensate subtracts KA (a - aref) and KW dw', () {
      final c = PaddleCalibration.parseShow(show)!;
      final b = c.compensate([0, 0, 0], [0, 2, 0], [1, 0, 0]);
      expect(b[2], closeTo(79.2 + 0.55, 1e-9));
      expect(c.compensate([5, 6, 7], null, null), [5, 6, 7]);
      // outputs use the compensated field
      final o = c.apply([1, 2, 3], null, accG: [0, 1, 0], dwRad: [0, 0, 0]);
      expect(o.single, closeTo(0, 1e-12));
    });

    test('shakeCommands and JSON round trip', () {
      final cmds = PaddleCalibration.shakeCommands(
        [31.4, -0.78, 0, 1, 2, 3, 100000, 0.001, -5],
        List.filled(9, 0.125),
        [0, 1, 0],
      );
      expect(cmds.first, 'cal acck 0 31.4 -0.78 0');
      expect(cmds[2], 'cal acck 2 100000 0.001 -5');
      expect(cmds[3], 'cal dwk 0 0.125 0.125 0.125');
      expect(cmds[6], 'cal aref 0 1 0');
      expect(cmds.last, 'cal save');
      final c = PaddleCalibration.parseShow(show)!;
      final back = PaddleCalibration.fromJson(c.toJson());
      expect(back.ka, c.ka);
      expect(back.kw, c.kw);
      expect(back.aref, c.aref);
      expect(c.toCommands().where((l) => l.startsWith('cal acck')).length, 3);
    });
  });
}
