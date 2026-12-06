import 'config.dart';
import 'node.dart';
import 'protocol.dart';

/// One sample in physical units, for apps that process the data themselves.
/// A channel the board had switched off is null, never 0.
final class PaddleReading {
  /// The board's per-sample counter (u16, wraps; restarts on parameter changes).
  final int seq;

  /// Board time in microseconds since the session's first sample, monotonic
  /// (corrected for the 71-minute wrap and for clock restarts).
  final int tUs;

  /// Hall field x y z in mT.
  final List<double?> hallMt;

  /// Acceleration x y z in g.
  final List<double?> accG;

  /// Angular rate x y z in °/s.
  final List<double?> gyroDps;

  /// Magnetometer x y z in µT.
  final List<double?> magUt;

  /// Hall chip temperature in °C, when the board sends it (`xtemp on`).
  final double? tempC;

  /// Calibrated outputs ([PaddleCalibration.outputNames] order), when the
  /// board has a calibration and the sample has all three Hall axes.
  final List<double>? outputs;

  /// Hall field x y z in µT with the shake compensation applied, when the
  /// calibration has shake terms (see shake.dart); otherwise null.
  final List<double>? hallCompUt;

  final PaddleSample sample;

  const PaddleReading({
    required this.seq,
    required this.tUs,
    required this.hallMt,
    required this.accG,
    required this.gyroDps,
    required this.magUt,
    required this.tempC,
    required this.outputs,
    required this.sample,
    this.hallCompUt,
  });

  double get tSeconds => tUs / 1e6;

  /// [dwRad]: angular acceleration from [AngularAccel], for the shake
  /// compensation.
  static PaddleReading of(PaddleSample s, int tUs, Scales k, PaddleCalibration? cal, {List<double>? dwRad}) {
    final c = cal != null && cal.valid ? cal : null;
    List<double?> group(int base) => [for (var c = base; c < base + 3; c++) s.has(c) ? s.raw[c] * k.factor(c) : null];
    return PaddleReading(
      seq: s.seq,
      tUs: tUs,
      hallMt: group(0),
      accG: group(3),
      gyroDps: group(6),
      magUt: group(9),
      tempC: s.tempC,
      outputs: c?.applySample(s, k.hallRangeMt, scales: k, dwRad: dwRad),
      hallCompUt: c != null && c.hasShake ? c.compensateSample(s, k, dwRad) : null,
      sample: s,
    );
  }
}

/// Board timestamps (u32 µs) to a monotonic µs count from the first sample.
/// The board's clock restarts when its timing mode changes; time then
/// continues from the last value instead of jumping back.
final class BoardClock {
  final _unwrap = TimeUnwrapper();
  int? _offset;
  int _last = 0;

  int toMicros(int tUs) {
    final us = _unwrap.unwrap(tUs);
    _offset ??= us;
    var t = us - _offset!;
    if (t < _last) {
      _offset = us - _last;
      t = _last;
    }
    return _last = t;
  }

  void reset() {
    _unwrap.reset();
    _offset = null;
    _last = 0;
  }
}
