import 'dart:math' as math;

/// Bench helpers for pulling a small Hall signal out of noise: a display
/// moving average and mean / standard deviation over a time window.
abstract final class Smoothing {
  /// Choices for the live view, as the approximate -3 dB frequency (0 = off).
  static const cutoffsHz = [0.0, 20.0, 10.0, 5.0, 2.0];

  /// Samples in a moving average whose -3 dB point is about [cutoffHz]
  /// (boxcar of N samples at rate fs: f-3dB ≈ 0.443 fs / N). 1 = no smoothing.
  static int boxcarLength(int rateHz, double cutoffHz) {
    if (cutoffHz <= 0 || rateHz <= 0) return 1;
    return math.max(1, (0.443 * rateHz / cutoffHz).round());
  }

  /// Trailing moving average over [n] samples. Null entries (channel off in
  /// that sample) are skipped and stay null.
  static List<double?> boxcar(List<double?> v, int n) {
    if (n <= 1) return v;
    final out = List<double?>.filled(v.length, null);
    final win = <double>[];
    var sum = 0.0;
    for (var i = 0; i < v.length; i++) {
      final x = v[i];
      if (x == null) continue;
      win.add(x);
      sum += x;
      if (win.length > n) sum -= win.removeAt(0);
      out[i] = sum / win.length;
    }
    return out;
  }
}

/// Mean and (sample) standard deviation of a set of values.
final class MeanSd {
  final double mean, sd, min, max;
  final int n;
  const MeanSd(this.mean, this.sd, this.min, this.max, this.n);

  double get peakToPeak => max - min;

  static MeanSd? of(Iterable<double> values) {
    var n = 0;
    var mean = 0.0, m2 = 0.0; // Welford
    var lo = double.infinity, hi = -double.infinity;
    for (final x in values) {
      n++;
      final d = x - mean;
      mean += d / n;
      m2 += d * (x - mean);
      if (x < lo) lo = x;
      if (x > hi) hi = x;
    }
    if (n == 0) return null;
    return MeanSd(mean, n > 1 ? math.sqrt(m2 / (n - 1)) : 0, lo, hi, n);
  }
}
