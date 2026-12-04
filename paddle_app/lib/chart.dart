import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:paddle_link/paddle_link.dart';

/// What a chart reads: samples in time order with per-channel values.
abstract interface class SeriesSource {
  int get length;
  double t(int i);
  bool has(int i, int channel);
  double value(int i, int channel);
  int lowerBound(double time);
}

final class LiveSource implements SeriesSource {
  final LiveBuffer b;
  final Scales scales;
  final List<double>? hallZero;
  LiveSource(this.b, this.scales, this.hallZero);
  @override
  int get length => b.length;
  @override
  double t(int i) => b.t(i);
  @override
  bool has(int i, int c) => b.has(i, c >= 12 ? 3 : c);
  @override
  double value(int i, int c) {
    if (c >= 12) return _norm(i, 3, scales.acc);
    final z = (c < 3 && hallZero != null) ? hallZero![c] : 0.0;
    return (b.raw(i, c) - z) * scales.factor(c);
  }

  double _norm(int i, int c0, double k) {
    final x = b.raw(i, c0) * k, y = b.raw(i, c0 + 1) * k, z = b.raw(i, c0 + 2) * k;
    return math.sqrt(x * x + y * y + z * z);
  }

  @override
  int lowerBound(double time) => b.lowerBound(time);
}

final class RecordingSource implements SeriesSource {
  final RecordingData d;
  final List<double> k;
  final List<double>? hallZero;
  RecordingSource(this.d, {this.hallZero}) : k = List.generate(12, d.header.config.scales.factor);
  @override
  int get length => d.length;
  @override
  double t(int i) => d.t[i];
  @override
  bool has(int i, int c) => d.has(c >= 12 ? 3 : c, i);
  @override
  double value(int i, int c) {
    if (c >= 12) {
      final x = d.rawAt(3, i) * k[3], y = d.rawAt(4, i) * k[3], z = d.rawAt(5, i) * k[3];
      return math.sqrt(x * x + y * y + z * z);
    }
    final zero = (c < 3 && hallZero != null) ? hallZero![c] : 0.0;
    return (d.rawAt(c, i) - zero) * k[c];
  }

  @override
  int lowerBound(double time) {
    var lo = 0, hi = d.length;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (d.t[m] < time) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo;
  }
}

/// Hall channels (0..2) through a trailing moving average of [n] samples;
/// other channels pass through. Built per frame: the first value request
/// fills a cache from that index to the newest sample, so a left-to-right
/// paint costs one pass.
final class SmoothedSource implements SeriesSource {
  final SeriesSource inner;
  final int n;
  final _cache = <int, (int, List<double?>)>{};
  SmoothedSource(this.inner, this.n);

  @override
  int get length => inner.length;
  @override
  double t(int i) => inner.t(i);
  @override
  bool has(int i, int c) => inner.has(i, c);
  @override
  int lowerBound(double time) => inner.lowerBound(time);
  @override
  double value(int i, int c) {
    if (n <= 1 || c >= 3) return inner.value(i, c);
    var e = _cache[c];
    if (e == null || i < e.$1 || i - e.$1 >= e.$2.length) {
      final start = math.max(0, i - 2 * n); // warm-up so the first shown value is a full average
      final raw = [for (var k = start; k < inner.length; k++) inner.has(k, c) ? inner.value(k, c) : null];
      e = (start, Smoothing.boxcar(raw, n));
      _cache[c] = e;
    }
    return e.$2[i - e.$1] ?? inner.value(i, c);
  }

  /// Mean / standard deviation of channel [c] over the last [seconds].
  MeanSd? recentStats(int c, {double seconds = 1}) {
    if (length == 0) return null;
    final from = lowerBound(t(length - 1) - seconds);
    return MeanSd.of([
      for (var i = from; i < length; i++)
        if (has(i, c)) value(i, c),
    ]);
  }
}

/// Channel groups shown as stacked panels. Channel 12 = |acc|.
final class ChartGroup {
  final String name, unit;
  final List<int> channels;
  final double minSpan;
  const ChartGroup(this.name, this.unit, this.channels, this.minSpan);
  static const hall = ChartGroup('霍尔', 'mT', [0, 1, 2], 0.02);
  static const acc = ChartGroup('加速度', 'g', [3, 4, 5], 0.05);
  static const accNorm = ChartGroup('合加速度', 'g', [12], 0.05);
  static const gyro = ChartGroup('角速度', '°/s', [6, 7, 8], 2);
  static const mag = ChartGroup('磁力计', 'µT', [9, 10, 11], 2);
  static const all = [hall, acc, accNorm, gyro, mag];
}

const axisColors = [Color(0xFFE53935), Color(0xFF43A047), Color(0xFF1E88E5)];
Color channelColor(int c) => c >= 12 ? const Color(0xFF8E24AA) : axisColors[c % 3];
String axisName(int c) => c >= 12 ? '|a|' : const ['X', 'Y', 'Z'][c % 3];

/// Y range that does not jump every frame: it grows at once when the data
/// needs more room and shrinks slowly, and its edges sit on "nice" steps.
final class YScale {
  double? lo, hi;

  void update(double dataLo, double dataHi, double minSpan) {
    if (!dataLo.isFinite || !dataHi.isFinite) return;
    if (dataHi - dataLo < minSpan) {
      final mid = (dataHi + dataLo) / 2;
      dataLo = mid - minSpan / 2;
      dataHi = mid + minSpan / 2;
    }
    final pad = (dataHi - dataLo) * 0.08;
    final step = SeriesPainter.niceStep((dataHi - dataLo + 2 * pad) / 4);
    final tLo = ((dataLo - pad) / step).floor() * step;
    final tHi = ((dataHi + pad) / step).ceil() * step;
    var l = lo, h = hi;
    if (l == null || h == null) {
      lo = tLo;
      hi = tHi;
      return;
    }
    // Grow immediately, shrink gently (about 1 s to settle at 60 fps).
    l = tLo < l ? tLo : l + (tLo - l) * 0.05;
    h = tHi > h ? tHi : h + (tHi - h) * 0.05;
    lo = l;
    hi = h;
  }

  void reset() => lo = hi = null;
}

/// One panel. Dense data is reduced to min/max per pixel column on a time
/// grid fixed to absolute time (so a scrolling curve does not shimmer);
/// sparse data is drawn point to point at its exact times.
class SeriesPainter extends CustomPainter {
  final SeriesSource src;
  final ChartGroup group;
  final Set<int> hiddenAxes;
  final double t0, t1;
  final Brightness brightness;
  final YScale? yScale;

  SeriesPainter({
    required this.src,
    required this.group,
    required this.hiddenAxes,
    required this.t0,
    required this.t1,
    required this.brightness,
    this.yScale,
    super.repaint,
  });

  static const leftPad = 52.0, bottomPad = 16.0;

  @override
  void paint(Canvas canvas, Size size) {
    final dark = brightness == Brightness.dark;
    final fg = dark ? Colors.white70 : Colors.black87;
    final grid = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.12)
      ..strokeWidth = 1;
    final plot = Rect.fromLTRB(leftPad, 4, size.width - 4, size.height - bottomPad);
    if (plot.width <= 10 || plot.height <= 10 || t1 <= t0) return;
    final chans = [
      for (final c in group.channels)
        if (!hiddenAxes.contains(c % 3) || c >= 12) c,
    ];
    final dt = (t1 - t0) / plot.width; // seconds per pixel
    final first = math.max(0, src.lowerBound(t0) - 1);
    final last = math.min(src.length, src.lowerBound(t1) + 1);
    final sparse = last - first <= plot.width * 1.5;

    // Data range over the visible part.
    var lo = double.infinity, hi = -double.infinity;
    for (var i = first; i < last; i++) {
      for (final c in chans) {
        if (!src.has(i, c)) continue;
        final v = src.value(i, c);
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
    }
    final hasData = lo.isFinite;
    double yLo, yHi;
    final ys = yScale ?? YScale();
    if (hasData) ys.update(lo, hi, group.minSpan);
    if (ys.lo == null) {
      yLo = -1;
      yHi = 1;
    } else {
      yLo = ys.lo!;
      yHi = ys.hi!;
    }
    double y(double v) => plot.bottom - (v - yLo) / (yHi - yLo) * plot.height;
    double x(double t) => plot.left + (t - t0) / dt;

    // grid + labels
    final step = niceStep((yHi - yLo) / 4);
    for (var v = (yLo / step).ceil() * step; v <= yHi + step * 1e-6; v += step) {
      final yy = y(v);
      canvas.drawLine(Offset(plot.left, yy), Offset(plot.right, yy), grid);
      _text(canvas, _fmt(v, step), Offset(plot.left - 4, yy), fg, alignRight: true);
    }
    final tStep = niceStep((t1 - t0) / 5);
    for (var t = (t0 / tStep).ceil() * tStep; t <= t1; t += tStep) {
      final xx = x(t);
      canvas.drawLine(Offset(xx, plot.top), Offset(xx, plot.bottom), grid);
      _text(canvas, '${_fmt(t, tStep)}s', Offset(xx, plot.bottom + 8), fg, center: true);
    }
    _text(canvas, group.unit, Offset(plot.left - 4, plot.top + 6), fg, alignRight: true, bold: true);
    if (!hasData) {
      _text(canvas, '无数据（${group.name}关闭或未收到）', plot.center, fg, center: true);
      return;
    }

    canvas.save();
    canvas.clipRect(plot);
    for (final c in chans) {
      final paint = Paint()
        ..color = channelColor(c)
        ..strokeWidth = 1.5
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true
        ..style = PaintingStyle.stroke;
      final path = Path();
      var open = false;
      if (sparse) {
        for (var i = first; i < last; i++) {
          if (!src.has(i, c)) continue;
          final p = Offset(x(src.t(i)), y(src.value(i, c)));
          open ? path.lineTo(p.dx, p.dy) : path.moveTo(p.dx, p.dy);
          open = true;
        }
      } else {
        // Buckets on an absolute grid: bucket k covers [k*dt, (k+1)*dt).
        var k = -1 << 62;
        double mn = 0, mx = 0, firstV = 0, lastV = 0;
        void flush() {
          if (k == -1 << 62) return;
          final xx = x((k + 0.5) * dt);
          // Enter at the first value, span min..max, leave at the last value,
          // so neighbouring columns join without spikes.
          open ? path.lineTo(xx, y(firstV)) : path.moveTo(xx, y(firstV));
          open = true;
          if (mx != mn) {
            path.lineTo(xx, y(firstV <= lastV ? mn : mx));
            path.lineTo(xx, y(firstV <= lastV ? mx : mn));
          }
          path.lineTo(xx, y(lastV));
        }

        for (var i = first; i < last; i++) {
          if (!src.has(i, c)) continue;
          final v = src.value(i, c);
          final b = (src.t(i) / dt).floor();
          if (b != k) {
            flush();
            k = b;
            mn = mx = firstV = v;
          } else {
            if (v < mn) mn = v;
            if (v > mx) mx = v;
          }
          lastV = v;
        }
        flush();
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  static double niceStep(double raw) {
    if (raw <= 0 || !raw.isFinite) return 1;
    final p = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final m = raw / p;
    return (m < 1.5
            ? 1
            : m < 3.5
            ? 2
            : m < 7.5
            ? 5
            : 10) *
        p;
  }

  static String _fmt(double v, double step) {
    final d = step >= 1 ? 0 : (-math.log(step) / math.ln10).ceil().clamp(0, 6);
    final s = v.toStringAsFixed(d);
    return s == '-0' || RegExp(r'^-0\.0*$').hasMatch(s) ? s.substring(1) : s;
  }

  void _text(
    Canvas c,
    String s,
    Offset at,
    Color color, {
    bool alignRight = false,
    bool center = false,
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: 10, color: color, fontWeight: bold ? FontWeight.bold : null),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight
        ? at.dx - tp.width
        : center
        ? at.dx - tp.width / 2
        : at.dx;
    tp.paint(c, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant SeriesPainter old) => true;
}

/// Small legend row: colored axis names, tap to hide/show an axis.
class AxisLegend extends StatelessWidget {
  final ChartGroup group;
  final Set<int> hidden;
  final ValueChanged<int> onToggle;
  final String Function(int channel)? valueText;
  const AxisLegend({super.key, required this.group, required this.hidden, required this.onToggle, this.valueText});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(group.name, style: const TextStyle(fontWeight: FontWeight.bold)),
        for (final c in group.channels)
          InkWell(
            onTap: c >= 12 ? null : () => onToggle(c % 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  color: hidden.contains(c % 3) && c < 12 ? Colors.grey : channelColor(c),
                ),
                const SizedBox(width: 4),
                Text(
                  '${axisName(c)}${valueText == null ? '' : ' ${valueText!(c)}'}',
                  style: TextStyle(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    decoration: hidden.contains(c % 3) && c < 12 ? TextDecoration.lineThrough : null,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
