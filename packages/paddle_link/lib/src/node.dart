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
  });

  static final _re = RegExp(
    r'^node (\S+), boots (\d+), saved (\w+), health (\w+) \(imu (\w+), hall (\w+)\), '
    r'checks (\d+), bad (\d+), reinit (\d+), temp (-?[\d.]+|-) C',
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
/// M entries are all zero are unused.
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

  const PaddleCalibration({
    this.valid = true,
    this.id = 0,
    this.names = const ['', '', ''],
    this.unit = '',
    this.m = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.b0 = const [0, 0, 0],
    this.tc = const [0, 0, 0],
    this.tref = 25,
  });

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
  List<double> apply(List<double> bUt, double? tempC) {
    final d = [for (var j = 0; j < 3; j++) bUt[j] - b0[j] - (tempC == null ? 0 : tc[j] * (tempC - tref))];
    return [for (final i in usedRows) m[3 * i] * d[0] + m[3 * i + 1] * d[1] + m[3 * i + 2] * d[2]];
  }

  /// Outputs for one sample, or null when it lacks a Hall axis. [hallRangeMt]
  /// converts the raw codes (code · range / 32768 mT).
  List<double>? applySample(PaddleSample s, int hallRangeMt) {
    if (!s.has(0) || !s.has(1) || !s.has(2)) return null;
    final k = hallRangeMt * 1000 / 32768.0;
    return apply([s.raw[0] * k, s.raw[1] * k, s.raw[2] * k], s.tempC);
  }

  static final _head = RegExp(r'^active: (valid|not saved), id (\d+), unit (\S+)');
  static final _row = RegExp(r'^m (\d) (\S+): (\S+) (\S+) (\S+)$');
  static final _b0 = RegExp(r'^b0 (\S+) (\S+) (\S+) uT, tc (\S+) (\S+) (\S+) uT/C, tref (\S+) C');

  /// Parses the `active:` block of `cal show`; null if it is missing.
  static PaddleCalibration? parseShow(Iterable<String> lines) {
    var inActive = false, sawHead = false;
    var valid = false, id = 0;
    var unit = '';
    final names = ['', '', ''];
    final m = List<double>.filled(9, 0);
    List<double>? b0, tc;
    var tref = 25.0;
    for (final raw in lines) {
      final l = raw.trim();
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
        inActive = false; // the block ends here; an "edit" block may follow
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
    );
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
    'cal save',
  ];

  static String _n(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : '$v';

  Map<String, Object> toJson() => {'id': id, 'names': names, 'unit': unit, 'm': m, 'b0': b0, 'tc': tc, 'tref': tref};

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
    );
  }
}
