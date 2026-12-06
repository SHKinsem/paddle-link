import 'dart:math' as math;

import 'config.dart';
import 'protocol.dart';

/// Shake compensation: when the paddle is swung or shaken, the magnet mount
/// bends a little under its own inertia and the Hall field moves with the
/// acceleration. The board's IMU sees the same motion, so
///
///   B_corr = B − KA · (a − aref) − KW · dω/dt
///
/// (B µT, a g, dω/dt rad/s²) removes most of it. KA and KW are fitted from a
/// ~20 s unloaded shake ([ShakeFit]); dω/dt is the difference of consecutive
/// gyro samples ([AngularAccel]), skipped (0) when the gyro is at full scale.

/// Gyro counts at or beyond this are treated as saturated (full scale 32767).
const int gyroSatCounts = 32700;

/// Angular acceleration from consecutive samples: (ω[n] − ω[n−1]) / Δt in
/// rad/s², per axis as on the board. An axis gives 0 for the first sample,
/// after a gap of more than [maxGapUs], or when either sample has it
/// saturated or missing.
final class AngularAccel {
  final int maxGapUs;
  List<int?>? _prev;
  int _prevT = 0;

  AngularAccel({this.maxGapUs = 50000});

  static const zero = <double>[0, 0, 0];

  static bool axisOk(PaddleSample s, int axis) => s.has(6 + axis) && s.raw[6 + axis].abs() < gyroSatCounts;

  /// No gyro axis is saturated or missing.
  static bool gyroOk(PaddleSample s) => axisOk(s, 0) && axisOk(s, 1) && axisOk(s, 2);

  List<double> next(PaddleSample s, int tUs, Scales k) {
    final prev = _prev;
    final dt = tUs - _prevT;
    _prev = [for (var i = 0; i < 3; i++) axisOk(s, i) ? s.raw[6 + i] : null];
    _prevT = tUs;
    if (prev == null || dt <= 0 || dt > maxGapUs) return zero;
    final f = k.gyro * math.pi / 180 / (dt / 1e6);
    return [
      for (var i = 0; i < 3; i++) (prev[i] == null || _prev![i] == null) ? 0.0 : (s.raw[6 + i] - prev[i]!) * f,
    ];
  }

  void reset() => _prev = null;
}

/// One sample for [ShakeFit]: time, Hall µT, acceleration g, gyro °/s.
final class ShakeSample {
  final double t;
  final List<double> hallUt, accG, gyroDps;
  final bool gyroSaturated;
  const ShakeSample(this.t, this.hallUt, this.accG, this.gyroDps, {this.gyroSaturated = false});
}

final class ShakeFitResult {
  /// KA row-major (Hall x/y/z × acc x/y/z), µT/g.
  final List<double> ka;

  /// KW row-major (Hall x/y/z × dω/dt x/y/z), µT per rad/s².
  final List<double> kw;

  /// Shake part of the Hall signal (1 s high-pass), standard deviation per
  /// axis before and after compensation, µT (5-fold cross-validated).
  final List<double> sdBefore, sdAfter;

  /// Samples used, samples left out around gyro saturation, |a| range.
  final int used, leftOut;
  final double accMin, accMax;

  const ShakeFitResult({
    required this.ka,
    required this.kw,
    required this.sdBefore,
    required this.sdAfter,
    required this.used,
    required this.leftOut,
    required this.accMin,
    required this.accMax,
  });

  /// Share of the shake signal removed per axis, 0..1 (can be negative).
  List<double> get removed => [for (var i = 0; i < 3; i++) sdBefore[i] > 0 ? 1 - sdAfter[i] / sdBefore[i] : 0];

  /// Enough motion for a fit worth keeping.
  bool get enoughMotion => accMax - accMin >= 2.0;
}

/// Least-squares fit of KA and KW (see [ShakeFit.fit]).
abstract final class ShakeFit {
  /// [data] in time order at a steady rate. Both the Hall field and the
  /// regressors (a, dω/dt) are high-passed with a [hpSeconds] moving average,
  /// so slow drift and grip changes do not enter the fit. Samples within
  /// [satPad] of a saturated gyro are left out. Throws [ArgumentError] when
  /// there are too few usable samples.
  static ShakeFitResult fit(List<ShakeSample> data, {double hpSeconds = 1.0, int satPad = 5, double blockSeconds = 3}) {
    final n = data.length;
    if (n < 50) throw ArgumentError('too few samples ($n)');
    final dur = data.last.t - data.first.t;
    final rate = dur > 0 ? (n - 1) / dur : 100.0;
    var w = (hpSeconds * rate).round();
    if (w < 3) w = 3;
    if (w.isEven) w++;

    // regressors: acc x y z, dω/dt x y z (backward difference, as on the board)
    final x = List.generate(n, (_) => List<double>.filled(6, 0));
    final y = List.generate(n, (i) => List<double>.of(data[i].hallUt));
    final bad = List<bool>.filled(n, false);
    for (var i = 0; i < n; i++) {
      final s = data[i];
      for (var j = 0; j < 3; j++) {
        x[i][j] = s.accG[j];
      }
      if (i > 0 && !s.gyroSaturated && !data[i - 1].gyroSaturated) {
        final dt = s.t - data[i - 1].t;
        if (dt > 0) {
          for (var j = 0; j < 3; j++) {
            x[i][3 + j] = (s.gyroDps[j] - data[i - 1].gyroDps[j]) * math.pi / 180 / dt;
          }
        }
      }
      if (s.gyroSaturated) {
        for (var k = math.max(0, i - satPad); k <= math.min(n - 1, i + satPad); k++) {
          bad[k] = true;
        }
      }
    }
    final xh = _highpass(x, w), yh = _highpass(y, w);
    final keep = <int>[];
    var leftOut = 0;
    for (var i = w; i < n - w; i++) {
      if (bad[i]) {
        leftOut++;
        continue;
      }
      keep.add(i);
    }
    if (keep.length < 50) throw ArgumentError('too few usable samples (${keep.length})');

    // full fit
    final coef = _solve(keep.map((i) => xh[i]).toList(), keep.map((i) => yh[i]).toList());
    // cross-validation: interleaved blocks
    final blockLen = math.max(1, (blockSeconds * rate).round());
    final sse = [0.0, 0.0, 0.0], ss = [0.0, 0.0, 0.0], mean = [0.0, 0.0, 0.0];
    for (final i in keep) {
      for (var a = 0; a < 3; a++) {
        mean[a] += yh[i][a] / keep.length;
      }
    }
    var tested = 0;
    for (var f = 0; f < 5; f++) {
      final tr = <int>[], te = <int>[];
      for (final i in keep) {
        ((i ~/ blockLen) % 5 == f ? te : tr).add(i);
      }
      if (te.isEmpty || tr.length < 20) continue;
      tested += te.length;
      final c = _solve(tr.map((i) => xh[i]).toList(), tr.map((i) => yh[i]).toList());
      for (final i in te) {
        final p = _predict(c, xh[i]);
        for (var a = 0; a < 3; a++) {
          final r = yh[i][a] - p[a];
          sse[a] += r * r;
        }
      }
    }
    // Every sample should have been predicted by a fit that did not see it;
    // otherwise sdAfter would claim more than the data can show.
    if (tested < keep.length) {
      throw ArgumentError('recording too short to cross-check the fit (${keep.length} samples, need ~${5 * blockLen} or more)');
    }
    for (final i in keep) {
      for (var a = 0; a < 3; a++) {
        final d = yh[i][a] - mean[a];
        ss[a] += d * d;
      }
    }
    var amin = double.infinity, amax = 0.0;
    for (final i in keep) {
      final a = math.sqrt(x[i][0] * x[i][0] + x[i][1] * x[i][1] + x[i][2] * x[i][2]);
      amin = math.min(amin, a);
      amax = math.max(amax, a);
    }
    return ShakeFitResult(
      ka: [for (var a = 0; a < 3; a++) for (var j = 0; j < 3; j++) coef[1 + j][a]],
      kw: [for (var a = 0; a < 3; a++) for (var j = 0; j < 3; j++) coef[4 + j][a]],
      sdBefore: [for (var a = 0; a < 3; a++) math.sqrt(ss[a] / keep.length)],
      sdAfter: [for (var a = 0; a < 3; a++) math.sqrt(sse[a] / keep.length)],
      used: keep.length,
      leftOut: leftOut,
      accMin: amin,
      accMax: amax,
    );
  }

  /// Columns minus their centred moving average over [w] samples.
  static List<List<double>> _highpass(List<List<double>> v, int w) {
    final n = v.length, m = v.first.length, h = w ~/ 2;
    final out = List.generate(n, (_) => List<double>.filled(m, 0));
    for (var c = 0; c < m; c++) {
      final pre = List<double>.filled(n + 1, 0);
      for (var i = 0; i < n; i++) {
        pre[i + 1] = pre[i] + v[i][c];
      }
      for (var i = 0; i < n; i++) {
        final lo = math.max(0, i - h), hi = math.min(n, i + h + 1);
        out[i][c] = v[i][c] - (pre[hi] - pre[lo]) / (hi - lo);
      }
    }
    return out;
  }

  /// Least squares with intercept: returns coef[1 + 6][3] (row 0 = intercept).
  static List<List<double>> _solve(List<List<double>> x, List<List<double>> y) {
    const p = 7;
    final ata = List.generate(p, (_) => List<double>.filled(p, 0));
    final aty = List.generate(p, (_) => List<double>.filled(3, 0));
    final row = List<double>.filled(p, 0);
    for (var i = 0; i < x.length; i++) {
      row[0] = 1;
      for (var j = 0; j < 6; j++) {
        row[1 + j] = x[i][j];
      }
      for (var a = 0; a < p; a++) {
        for (var b = a; b < p; b++) {
          ata[a][b] += row[a] * row[b];
        }
        for (var k = 0; k < 3; k++) {
          aty[a][k] += row[a] * y[i][k];
        }
      }
    }
    for (var a = 0; a < p; a++) {
      for (var b = 0; b < a; b++) {
        ata[a][b] = ata[b][a];
      }
      ata[a][a] += 1e-9 * (ata[a][a] + 1); // keeps an all-zero column solvable
    }
    // Gaussian elimination with partial pivoting, 3 right-hand sides.
    for (var c = 0; c < p; c++) {
      var piv = c;
      for (var r = c + 1; r < p; r++) {
        if (ata[r][c].abs() > ata[piv][c].abs()) piv = r;
      }
      final t = ata[c];
      ata[c] = ata[piv];
      ata[piv] = t;
      final u = aty[c];
      aty[c] = aty[piv];
      aty[piv] = u;
      final d = ata[c][c];
      if (d == 0) continue;
      for (var r = c + 1; r < p; r++) {
        final f = ata[r][c] / d;
        if (f == 0) continue;
        for (var k = c; k < p; k++) {
          ata[r][k] -= f * ata[c][k];
        }
        for (var k = 0; k < 3; k++) {
          aty[r][k] -= f * aty[c][k];
        }
      }
    }
    final coef = List.generate(p, (_) => List<double>.filled(3, 0));
    for (var c = p - 1; c >= 0; c--) {
      for (var k = 0; k < 3; k++) {
        var s = aty[c][k];
        for (var j = c + 1; j < p; j++) {
          s -= ata[c][j] * coef[j][k];
        }
        coef[c][k] = ata[c][c] == 0 ? 0 : s / ata[c][c];
      }
    }
    return coef;
  }

  static List<double> _predict(List<List<double>> c, List<double> x) => [
    for (var k = 0; k < 3; k++) c[0][k] + [for (var j = 0; j < 6; j++) c[1 + j][k] * x[j]].reduce((a, b) => a + b),
  ];
}
