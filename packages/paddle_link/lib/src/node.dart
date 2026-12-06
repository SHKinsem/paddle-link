import 'config.dart';
import 'protocol.dart';

/// Which firmware a board runs, from its BLE name (and, once connected, the
/// `fw` field of `status`).
enum PaddleBoardKind {
  /// paddle_bench: bench tool, `PADDLE-BENCH`.
  bench,

  /// paddle_node 0.4+: production node with saved settings and calibration,
  /// `PADDLE-NODE-XXXX`.
  node,

  /// paddle_tdma_lab: TDMA experiments, no sensor stream (`PADDLE-LAB-*`).
  lab,

  unknown;

  static PaddleBoardKind fromName(String? name) {
    final n = (name ?? '').toUpperCase();
    if (n.startsWith('PADDLE-NODE')) return node;
    if (n.startsWith('PADDLE-BENCH')) return bench;
    if (n.startsWith('PADDLE-LAB')) return lab;
    return unknown;
  }

  static PaddleBoardKind fromFirmware(String fw) => fw.startsWith('paddle_node')
      ? node
      : fw.startsWith('paddle_bench')
      ? bench
      : unknown;

  /// Has a sensor stream the app can show.
  bool get streams => this == bench || this == node || this == unknown;
}

/// The `node ...` line of `status` (paddle_node 0.4+):
/// `node PADDLE-NODE-1A2B, boots 12, saved yes, health ok (imu ok, hall ok),
/// checks 340, bad 0, reinit 0, temp 24.3 C`.
final class NodeStatus {
  final String name;
  final int boots, checks, bad, reinits;

  /// Settings were stored with `save` (otherwise the board runs defaults).
  final bool settingsSaved;
  final bool healthOk, imuOk, hallOk;

  /// Hall chip temperature, null when the chip gave none.
  final double? tempC;

  /// paddle_node 0.4.2+: IMU part (`lsm6dso` / `lsm6dso32`) and how it was
  /// chosen (detected / saved / set / assumed); null on older firmware.
  final String? imuPart, imuPartHow;

  bool get isDso32 => imuPart == 'lsm6dso32';

  const NodeStatus({
    required this.name,
    required this.boots,
    required this.settingsSaved,
    required this.healthOk,
    required this.imuOk,
    required this.hallOk,
    required this.checks,
    required this.bad,
    required this.reinits,
    this.tempC,
    this.imuPart,
    this.imuPartHow,
  });

  static final _re = RegExp(
    r'^node (\S+), boots (\d+), saved (\w+), health (\w+) \(imu (\w+), hall (\w+)\), '
    r'checks (\d+), bad (\d+), reinit (\d+), temp (-?[\d.]+|-) C(?:, imu (\w+) \((\w+)\))?',
  );

  /// The node line among [lines], or null (paddle_bench has none).
  static NodeStatus? parse(Iterable<String> lines) {
    for (final l in lines) {
      final m = _re.firstMatch(l.trim());
      if (m == null) continue;
      return NodeStatus(
        name: m[1]!,
        boots: int.parse(m[2]!),
        settingsSaved: m[3] == 'yes',
        healthOk: m[4] == 'ok',
        imuOk: m[5] == 'ok',
        hallOk: m[6] == 'ok',
        checks: int.parse(m[7]!),
        bad: int.parse(m[8]!),
        reinits: int.parse(m[9]!),
        tempC: double.tryParse(m[10]!),
        imuPart: m[11],
        imuPartHow: m[12],
      );
    }
    return null;
  }
}

/// The `cal ...` line of `status`: which calibration is active, without the
/// numbers (`cal show` has those, see [PaddleCalibration.parseShow]).
final class CalSummary {
  final bool valid;
  final int id;
  final List<String> outputs;
  final String unit;
  final double tref;
  const CalSummary({this.valid = false, this.id = 0, this.outputs = const [], this.unit = '', this.tref = 0});

  static final _re = RegExp(r'^cal id (\d+), outputs(.*), unit (\S+), tref (-?[\d.]+) C');

  /// Null when [lines] has no cal line (paddle_bench).
  static CalSummary? parse(Iterable<String> lines) {
    for (final raw in lines) {
      final l = raw.trim();
      if (l == 'cal none') return const CalSummary();
      final m = _re.firstMatch(l);
      if (m == null) continue;
      return CalSummary(
        valid: true,
        id: int.parse(m[1]!),
        outputs: m[2]!.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(),
        unit: m[3] == '-' ? '' : m[3]!,
        tref: double.parse(m[4]!),
      );
    }
    return null;
  }
}

/// A paddle_node calibration. The board stores it and sends raw Hall values;
/// receivers compute the outputs (bend, twist, force …) with [apply]:
///
///   out[i] = Σj M[i][j] · (B[j] − B0[j] − TC[j] · (T − TREF))
///
/// B is the Hall field in µT, T the Hall chip temperature in °C. Rows whose
/// M entries are all zero are unused. With shake compensation (paddle_node
/// with `cal acck/dwk/aref`), B is first corrected for the acceleration a (g)
/// and angular acceleration dω/dt (rad/s²), see shake.dart:
///
///   B ← B − KA · (a − AREF) − KW · dω/dt
final class PaddleCalibration {
  static const rows = 3;

  final bool valid;
  final int id;

  /// Row names, '' when unnamed.
  final List<String> names;
  final String unit;

  /// M[i][j], row-major (9 values).
  final List<double> m;
  final List<double> b0, tc;
  final double tref;

  /// Shake compensation, row-major (Hall x/y/z × x/y/z): KA µT/g, KW µT per
  /// rad/s²; AREF the acceleration (g) when B0 was taken. Zeros = none.
  final List<double> ka, kw, aref;

  const PaddleCalibration({
    this.valid = true,
    this.id = 0,
    this.names = const ['', '', ''],
    this.unit = '',
    this.m = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.b0 = const [0, 0, 0],
    this.tc = const [0, 0, 0],
    this.tref = 25,
    this.ka = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.kw = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.aref = const [0, 0, 0],
  });

  /// Has shake compensation terms.
  bool get hasShake => ka.any((v) => v != 0) || kw.any((v) => v != 0);

  /// [bUt] corrected for acceleration [accG] (g) and angular acceleration
  /// [dwRad] (rad/s²); unchanged without shake terms or a missing input.
  List<double> compensate(List<double> bUt, List<double>? accG, List<double>? dwRad) {
    if (!hasShake || accG == null) return bUt;
    final da = [for (var j = 0; j < 3; j++) accG[j] - aref[j]];
    final dw = dwRad ?? const [0.0, 0.0, 0.0];
    return [
      for (var i = 0; i < 3; i++)
        bUt[i] -
            ka[3 * i] * da[0] - ka[3 * i + 1] * da[1] - ka[3 * i + 2] * da[2] -
            kw[3 * i] * dw[0] - kw[3 * i + 1] * dw[1] - kw[3 * i + 2] * dw[2],
    ];
  }

  bool rowUsed(int i) => m[3 * i] != 0 || m[3 * i + 1] != 0 || m[3 * i + 2] != 0;

  /// Indices of the rows in use, in order.
  List<int> get usedRows => [
    for (var i = 0; i < rows; i++)
      if (rowUsed(i)) i,
  ];

  /// Output names of the used rows (`out1`… for unnamed rows).
  List<String> get outputNames => [for (final i in usedRows) names[i].isEmpty ? 'out${i + 1}' : names[i]];

  /// Outputs of the used rows for a Hall field [bUt] (µT, x y z). With
  /// [tempC] null the temperature term is left out, as on the board.
  /// [accG] / [dwRad]: for shake compensation (left out when null).
  List<double> apply(List<double> bUt, double? tempC, {List<double>? accG, List<double>? dwRad}) {
    final b = compensate(bUt, accG, dwRad);
    final d = [for (var j = 0; j < 3; j++) b[j] - b0[j] - (tempC == null ? 0 : tc[j] * (tempC - tref))];
    return [for (final i in usedRows) m[3 * i] * d[0] + m[3 * i + 1] * d[1] + m[3 * i + 2] * d[2]];
  }

  /// Outputs for one sample, or null when it lacks a Hall axis. [hallRangeMt]
  /// converts the raw codes (code · range / 32768 mT). [scales] and [dwRad]
  /// (from [AngularAccel]) enable the shake compensation.
  List<double>? applySample(PaddleSample s, int hallRangeMt, {Scales? scales, List<double>? dwRad}) {
    final b = hallUt(s, hallRangeMt);
    if (b == null) return null;
    return apply(b, s.tempC, accG: scales == null ? null : accOf(s, scales), dwRad: dwRad);
  }

  /// Shake-compensated Hall field (µT) of one sample, or null when it lacks
  /// a Hall or accelerometer axis.
  List<double>? compensateSample(PaddleSample s, Scales scales, List<double>? dwRad) {
    final b = hallUt(s, scales.hallRangeMt), a = accOf(s, scales);
    if (b == null || a == null) return null;
    return compensate(b, a, dwRad);
  }

  static List<double>? hallUt(PaddleSample s, int hallRangeMt) {
    if (!s.has(0) || !s.has(1) || !s.has(2)) return null;
    final k = hallRangeMt * 1000 / 32768.0;
    return [s.raw[0] * k, s.raw[1] * k, s.raw[2] * k];
  }

  static List<double>? accOf(PaddleSample s, Scales k) {
    if (!s.has(3) || !s.has(4) || !s.has(5)) return null;
    return [s.raw[3] * k.acc, s.raw[4] * k.acc, s.raw[5] * k.acc];
  }

  static final _head = RegExp(r'^active: (valid|not saved), id (\d+), unit (\S+)');
  static final _row = RegExp(r'^m (\d) (\S+): (\S+) (\S+) (\S+)$');
  static final _b0 = RegExp(r'^b0 (\S+) (\S+) (\S+) uT, tc (\S+) (\S+) (\S+) uT/C, tref (\S+) C');
  static final _k = RegExp(r'^(acck|dwk) (\d): (\S+) (\S+) (\S+)$');
  static final _aref = RegExp(r'^aref (\S+) (\S+) (\S+) g$');

  /// Parses the `active:` block of `cal show`; null if it is missing.
  static PaddleCalibration? parseShow(Iterable<String> lines) {
    var inActive = false, sawHead = false;
    var valid = false, id = 0;
    var unit = '';
    final names = ['', '', ''];
    final m = List<double>.filled(9, 0);
    List<double>? b0, tc;
    var tref = 25.0;
    final ka = List<double>.filled(9, 0), kw = List<double>.filled(9, 0);
    var aref = const <double>[0, 0, 0];
    var shakeLines = false; // right after b0: acck/dwk/aref lines (newer firmware)
    for (final raw in lines) {
      final l = raw.trim();
      if (shakeLines) {
        final k = _k.firstMatch(l);
        if (k != null) {
          final i = int.parse(k[2]!);
          if (i < rows) {
            final dst = k[1] == 'acck' ? ka : kw;
            for (var j = 0; j < 3; j++) {
              dst[3 * i + j] = double.tryParse(k[3 + j]!) ?? 0;
            }
          }
          continue;
        }
        final a = _aref.firstMatch(l);
        if (a != null) {
          aref = [for (var j = 0; j < 3; j++) double.tryParse(a[1 + j]!) ?? 0];
          shakeLines = false;
          continue;
        }
        shakeLines = false;
      }
      final h = _head.firstMatch(l);
      if (h != null) {
        inActive = sawHead = true;
        valid = h[1] == 'valid';
        id = int.parse(h[2]!);
        unit = h[3] == '-' ? '' : h[3]!;
        continue;
      }
      if (!inActive) continue;
      final r = _row.firstMatch(l);
      if (r != null) {
        final i = int.parse(r[1]!);
        if (i >= rows) continue;
        names[i] = r[2] == '-' ? '' : r[2]!;
        for (var j = 0; j < 3; j++) {
          m[3 * i + j] = double.tryParse(r[3 + j]!) ?? 0;
        }
        continue;
      }
      final b = _b0.firstMatch(l);
      if (b != null) {
        b0 = [for (var j = 0; j < 3; j++) double.tryParse(b[1 + j]!) ?? 0];
        tc = [for (var j = 0; j < 3; j++) double.tryParse(b[4 + j]!) ?? 0];
        tref = double.tryParse(b[7]!) ?? 25;
        inActive = false; // the block ends here (or after aref); an "edit" block may follow
        shakeLines = true;
      }
    }
    if (!sawHead || b0 == null) return null;
    return PaddleCalibration(
      valid: valid,
      id: id,
      names: names,
      unit: unit,
      m: List.unmodifiable(m),
      b0: List.unmodifiable(b0),
      tc: List.unmodifiable(tc!),
      tref: tref,
      ka: List.unmodifiable(ka),
      kw: List.unmodifiable(kw),
      aref: List.unmodifiable(aref),
    );
  }

  /// Commands that set only the shake terms (keeps M, B0, TC; ends with
  /// `cal save`).
  static List<String> shakeCommands(List<double> ka, List<double> kw, List<double> aref) => [
    for (var i = 0; i < rows; i++) 'cal acck $i ${_g(ka[3 * i])} ${_g(ka[3 * i + 1])} ${_g(ka[3 * i + 2])}',
    for (var i = 0; i < rows; i++) 'cal dwk $i ${_g(kw[3 * i])} ${_g(kw[3 * i + 1])} ${_g(kw[3 * i + 2])}',
    'cal aref ${aref.map(_g).join(' ')}',
    'cal save',
  ];

  static String _g(double v) {
    final t = v.toStringAsPrecision(6);
    final e = t.indexOf('e');
    var mant = e < 0 ? t : t.substring(0, e);
    if (mant.contains('.')) mant = mant.replaceFirst(RegExp(r'\.?0+$'), '');
    return e < 0 ? mant : mant + t.substring(e);
  }

  /// Console commands that make this the board's active calibration (ends
  /// with `cal save`). Names and unit must be single words.
  List<String> toCommands() => [
    'cal new',
    for (var i = 0; i < rows; i++) 'cal m $i ${_n(m[3 * i])} ${_n(m[3 * i + 1])} ${_n(m[3 * i + 2])}',
    'cal b0 ${b0.map(_n).join(' ')}',
    'cal tc ${tc.map(_n).join(' ')}',
    'cal tref ${_n(tref)}',
    for (var i = 0; i < rows; i++)
      if (names[i].isNotEmpty) 'cal name $i ${names[i]}',
    if (unit.isNotEmpty) 'cal unit $unit',
    'cal id $id',
    if (hasShake) ...shakeCommands(ka, kw, aref) else 'cal save',
  ];

  static String _n(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : '$v';

  Map<String, Object> toJson() => {
    'id': id,
    'names': names,
    'unit': unit,
    'm': m,
    'b0': b0,
    'tc': tc,
    'tref': tref,
    if (hasShake) ...{'ka': ka, 'kw': kw, 'aref': aref},
  };

  static PaddleCalibration fromJson(Map<String, Object?> j) {
    List<double> list(String k, int n) {
      final v = (j[k] as List?)?.map((e) => (e as num).toDouble()).toList() ?? const [];
      return v.length == n ? v : List.filled(n, 0.0);
    }

    final names = (j['names'] as List?)?.map((e) => '$e').toList() ?? const [];
    return PaddleCalibration(
      id: (j['id'] as num?)?.toInt() ?? 0,
      names: names.length == rows ? names : const ['', '', ''],
      unit: j['unit'] as String? ?? '',
      m: list('m', 9),
      b0: list('b0', 3),
      tc: list('tc', 3),
      tref: (j['tref'] as num?)?.toDouble() ?? 25,
      ka: list('ka', 9),
      kw: list('kw', 9),
      aref: list('aref', 3),
    );
  }
}

/// The `bat ...` line of `status` (paddle_node 0.4.1+), e.g.
/// `bat 3.921 V ~70 %, charging no, usb yes, ntc cell 24.1 C, ntc mag not fitted`
/// or `bat none (charger output 4.10-4.20 V), charging no, usb yes, ...`.
final class PowerStatus {
  /// Battery voltage and rough charge; null with no battery or not read yet.
  final double? volts;
  final int? percent;
  final bool noBattery, charging, usb;

  /// Carrier thermistors by name (`cell`, `mag`): °C, or null with [ntcNotes]
  /// saying why (`not fitted`, `open` …).
  final Map<String, double?> ntcC;
  final Map<String, String> ntcNotes;

  /// The line as the board printed it.
  final String line;

  const PowerStatus({
    required this.line,
    this.volts,
    this.percent,
    this.noBattery = false,
    this.charging = false,
    this.usb = false,
    this.ntcC = const {},
    this.ntcNotes = const {},
  });

  static final _v = RegExp(r'^bat (\d+\.\d+) V ~(-?\d+) %');
  static final _ntc = RegExp(r'ntc (\w+) ([^,]+)');

  static PowerStatus? parse(Iterable<String> lines) {
    for (final raw in lines) {
      final l = raw.trim();
      if (!l.startsWith('bat ') || l.startsWith('bat trim') || l.startsWith('bat detail')) continue;
      final v = _v.firstMatch(l);
      final ntcC = <String, double?>{};
      final notes = <String, String>{};
      for (final m in _ntc.allMatches(l)) {
        final val = m[2]!.trim();
        final c = RegExp(r'^(-?[\d.]+) C$').firstMatch(val);
        ntcC[m[1]!] = c == null ? null : double.parse(c[1]!);
        if (c == null) notes[m[1]!] = val;
      }
      return PowerStatus(
        line: l,
        volts: v == null ? null : double.parse(v[1]!),
        percent: v == null ? null : int.parse(v[2]!),
        noBattery: l.startsWith('bat none'),
        charging: l.contains('charging yes'),
        usb: l.contains('usb yes'),
        ntcC: ntcC,
        ntcNotes: notes,
      );
    }
    return null;
  }
}

/// The `link ...` line of `status` (paddle_node 0.5+): the board-to-board
/// radio link. [role] is `off`, `node` or `hub`; the rest is kept as text.
final class LinkStatus {
  final String role;
  final String line;

  /// Node: locked onto a hub's beacons.
  final bool locked;
  const LinkStatus({required this.role, required this.line, this.locked = false});

  static LinkStatus? parse(Iterable<String> lines) {
    for (final raw in lines) {
      final m = RegExp(r'^link (off|node|hub)\b').firstMatch(raw.trim());
      if (m == null) continue;
      final l = raw.trim();
      return LinkStatus(role: m[1]!, line: l, locked: m[1] == 'node' && l.contains(', locked,'));
    }
    return null;
  }
}

/// A colour for the RGB LED chain (`rgb r g b`), 0..255 per channel.
final class RgbColor {
  final int r, g, b;
  const RgbColor(this.r, this.g, this.b);

  /// [base] scaled so its brightest channel is [level] (0..255).
  static RgbColor scaled(RgbColor base, int level) {
    final m = [base.r, base.g, base.b].reduce((a, b) => a > b ? a : b);
    if (m == 0 || level <= 0) return const RgbColor(0, 0, 0);
    int c(int v) => v == 0 ? 0 : (v * level / m).round().clamp(1, 255);
    return RgbColor(c(base.r), c(base.g), c(base.b));
  }

  bool get isOff => r == 0 && g == 0 && b == 0;

  @override
  bool operator ==(Object other) => other is RgbColor && other.r == r && other.g == g && other.b == b;
  @override
  int get hashCode => Object.hash(r, g, b);
  @override
  String toString() => '$r $g $b';
}
