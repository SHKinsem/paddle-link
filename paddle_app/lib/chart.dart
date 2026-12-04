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

/// One panel: min/max decimated per pixel column, auto Y range.
class SeriesPainter extends CustomPainter {
  final SeriesSource src;
  final ChartGroup group;
  final Set<int> hiddenAxes;
  final double t0, t1;
  final Brightness brightness;
  final double? fixedMin, fixedMax;

  SeriesPainter({
    required this.src,
    required this.group,
    required this.hiddenAxes,
    required this.t0,
    required this.t1,
    required this.brightness,
    this.fixedMin,
    this.fixedMax,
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
    final chans = [for (final c in group.channels) if (!hiddenAxes.contains(c % 3) || c >= 12) c];
    final cols = plot.width.floor();
    final dt = (t1 - t0) / cols;
    final mins = List.generate(chans.length, (_) => List<double>.filled(cols, double.nan));
    final maxs = List.generate(chans.length, (_) => List<double>.filled(cols, double.nan));
    var lo = double.infinity, hi = -double.infinity;
    final n = src.length;
    for (var i = math.max(0, src.lowerBound(t0) - 1); i < n; i++) {
      final t = src.t(i);
      if (t > t1) break;
      final col = ((t - t0) / dt).floor().clamp(0, cols - 1);
      for (var k = 0; k < chans.length; k++) {
        final c = chans[k];
        if (!src.has(i, c)) continue;
        final v = src.value(i, c);
        final mn = mins[k][col], mx = maxs[k][col];
        if (mn.isNaN || v < mn) mins[k][col] = v;
        if (mx.isNaN || v > mx) maxs[k][col] = v;
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
    }
    if (fixedMin != null && fixedMax != null) {
      lo = fixedMin!;
      hi = fixedMax!;
    }
    final hasData = lo.isFinite;
    if (!hasData) {
      lo = -1;
      hi = 1;
    }
    if (hi - lo < group.minSpan) {
      final mid = (hi + lo) / 2;
      lo = mid - group.minSpan / 2;
      hi = mid + group.minSpan / 2;
    } else if (fixedMin == null) {
      final pad = (hi - lo) * 0.06;
      lo -= pad;
      hi += pad;
    }
    double y(double v) => plot.bottom - (v - lo) / (hi - lo) * plot.height;

    // grid + labels
    final step = _niceStep((hi - lo) / 4);
    for (var v = (lo / step).ceil() * step; v <= hi; v += step) {
      final yy = y(v);
      canvas.drawLine(Offset(plot.left, yy), Offset(plot.right, yy), grid);
      _text(canvas, _fmt(v, step), Offset(plot.left - 4, yy), fg, alignRight: true);
    }
    final tStep = _niceStep((t1 - t0) / 5);
    for (var t = (t0 / tStep).ceil() * tStep; t <= t1; t += tStep) {
      final xx = plot.left + (t - t0) / (t1 - t0) * plot.width;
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
    for (var k = 0; k < chans.length; k++) {
      final paint = Paint()
        ..color = channelColor(chans[k])
        ..strokeWidth = 1.3
        ..style = PaintingStyle.stroke;
      final path = Path();
      var open = false;
      for (var col = 0; col < cols; col++) {
        final mn = mins[k][col];
        if (mn.isNaN) continue; // gap: keep the line going over empty columns
        final x = plot.left + col + 0.5;
        final a = y(mn), b = y(maxs[k][col]);
        if (!open) {
          path.moveTo(x, a);
          open = true;
        } else {
          path.lineTo(x, a);
        }
        if (b != a) path.lineTo(x, b);
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  static double _niceStep(double raw) {
    if (raw <= 0 || !raw.isFinite) return 1;
    final p = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final m = raw / p;
    return (m < 1.5 ? 1 : m < 3.5 ? 2 : m < 7.5 ? 5 : 10) * p;
  }

  static String _fmt(double v, double step) {
    final d = step >= 1 ? 0 : (-math.log(step) / math.ln10).ceil().clamp(0, 6);
    final s = v.toStringAsFixed(d);
    return s == '-0' || RegExp(r'^-0\.0*$').hasMatch(s) ? s.substring(1) : s;
  }

  void _text(Canvas c, String s, Offset at, Color color, {bool alignRight = false, bool center = false, bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: 10, color: color, fontWeight: bold ? FontWeight.bold : null)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight ? at.dx - tp.width : center ? at.dx - tp.width / 2 : at.dx;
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
            child: Row(mainAxisSize: MainAxisSize.min, children: [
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
            ]),
          ),
      ],
    );
  }
}
