import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:paddle_link/paddle_link.dart';

/// 晃动校准: the paddle unloaded, held right next to the sensor, swung and
/// shaken for ~20 s. Fits how much the Hall field follows the acceleration
/// and angular acceleration ([ShakeFit]) and writes the result into the
/// board's calibration ([PaddleSession.writeShakeCompensation]).
class ShakeCalPage extends StatefulWidget {
  final PaddleSession session;
  final Duration shakeTime;
  const ShakeCalPage({super.key, required this.session, this.shakeTime = const Duration(seconds: 20)});

  @override
  State<ShakeCalPage> createState() => _ShakeCalPageState();
}

enum _Phase { ready, hold, shake, result, writing, zeroWait, zeroing, done }

class _ShakeCalPageState extends State<ShakeCalPage> {
  static const holdTime = Duration(seconds: 2);
  _Phase phase = _Phase.ready;
  StreamSubscription<PaddleReading>? _sub;
  Timer? _timer;
  final _hold = <List<double>>[];
  final _data = <ShakeSample>[];
  DateTime _phaseStart = DateTime.now();
  double _accMax = 0;
  final _accPeak = [0.0, 0.0, 0.0];
  ShakeFitResult? _fit;
  String? _error;
  List<double>? _aref;

  PaddleSession get s => widget.session;

  String? get _blocker {
    final c = s.config;
    if (!s.connected) return '板子没连上';
    if (s.recording) return '正在录制，先停止录制';
    if (!c.hallOn || c.hallAxes != 'xyz') return '需要霍尔开启且三轴都转换（参数页：霍尔通道 XYZ）';
    if (!c.imuOn) return '需要 IMU 开启';
    if (c.rateHz < 50) return '采样频率至少 50 Hz（建议 100 Hz）';
    return null;
  }

  @override
  void dispose() {
    _sub?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  void _start() {
    _hold.clear();
    _data.clear();
    _accMax = 0;
    for (var i = 0; i < 3; i++) {
      _accPeak[i] = 0;
    }
    _fit = null;
    _error = null;
    _sub?.cancel();
    _sub = s.readings.listen(_onReading);
    _setPhase(_Phase.hold);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) => _tick());
  }

  void _setPhase(_Phase p) {
    phase = p;
    _phaseStart = DateTime.now();
    if (mounted) setState(() {});
  }

  void _onReading(PaddleReading r) {
    final h = r.hallMt, a = r.accG, g = r.gyroDps;
    if (h.any((v) => v == null) || a.any((v) => v == null) || g.any((v) => v == null)) return;
    final acc = [for (final v in a) v!];
    if (phase == _Phase.hold) {
      _hold.add(acc);
    } else if (phase == _Phase.shake) {
      final sat = [for (var c = 6; c < 9; c++) r.sample.raw[c].abs() >= gyroSatCounts].any((x) => x);
      _data.add(ShakeSample(r.tSeconds, [for (final v in h) v! * 1000], acc, [for (final v in g) v!], gyroSaturated: sat));
      _accMax = math.max(_accMax, math.sqrt(acc[0] * acc[0] + acc[1] * acc[1] + acc[2] * acc[2]));
      for (var i = 0; i < 3; i++) {
        _accPeak[i] = math.max(_accPeak[i], acc[i].abs());
      }
    }
  }

  void _tick() {
    final el = DateTime.now().difference(_phaseStart);
    if (phase == _Phase.hold && el >= holdTime) {
      _setPhase(_Phase.shake);
    } else if (phase == _Phase.shake && el >= widget.shakeTime) {
      _finish();
    } else if (mounted) {
      setState(() {});
    }
  }

  void _finish() {
    _timer?.cancel();
    _sub?.cancel();
    _sub = null;
    if (_hold.length < 10) {
      _error = '静止阶段没收到数据（${_hold.length} 个样本）';
      _setPhase(_Phase.ready);
      return;
    }
    _aref = [for (var i = 0; i < 3; i++) _hold.map((v) => v[i]).reduce((x, y) => x + y) / _hold.length];
    try {
      _fit = ShakeFit.fit(_data);
      _setPhase(_Phase.result);
    } on ArgumentError catch (e) {
      _error = '数据不够，没法拟合：${e.message}';
      _setPhase(_Phase.ready);
    }
  }

  void _cancel() {
    _timer?.cancel();
    _sub?.cancel();
    _sub = null;
    _setPhase(_Phase.ready);
  }

  /// Writes the terms, then re-zeros: B0 and AREF must describe the same
  /// still pose, or KA · (a − AREF) would shift every calibrated output by a
  /// constant. `cal zero` (paddle_node 0.7.6+) takes B0, AREF and TREF together.
  Future<void> _write() async {
    final f = _fit!;
    _error = null;
    _setPhase(_Phase.writing);
    final ok = await s.writeShakeCompensation(f.ka, f.kw, _aref!);
    if (!mounted) return;
    if (!ok) {
      _error = '写入失败：${s.lastError ?? ''}';
      _setPhase(_Phase.result);
      return;
    }
    _setPhase(_Phase.zeroWait);
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    _setPhase(_Phase.zeroing);
    final z = await s.calZero();
    if (!mounted) return;
    if (!z) _error = '系数已写入，但取零点失败：${s.lastError ?? ''}。请桨不受力时在节点页点「现场取零点」。';
    _setPhase(_Phase.done);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final blocker = _blocker;
    final el = DateTime.now().difference(_phaseStart);
    return Scaffold(
      appBar: AppBar(title: const Text('晃动校准')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (phase == _Phase.ready) ...[
            Text('桨甩动时，磁铁座会因为惯性轻微变形，霍尔读数跟着动。这一步测出它跟加速度的关系，之后实时扣掉。', style: t.bodyMedium),
            const SizedBox(height: 12),
            const _Step(n: 1, text: '桨不加任何负载。手握在传感器旁边、靠桨叶的那一侧。'),
            const _Step(n: 2, text: '点开始后先握住不动 2 秒。'),
            _Step(n: 3, text: '然后用力甩 ${widget.shakeTime.inSeconds} 秒：前后、左右、上下都甩，再转几下。别让桨碰到东西。'),
            const SizedBox(height: 16),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (blocker != null) Text(blocker, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: blocker == null ? _start : null,
              icon: const Icon(Icons.play_arrow),
              label: const Text('开始'),
            ),
          ],
          if (phase == _Phase.hold) ...[
            Text('握住不动', style: t.headlineMedium),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: (el.inMilliseconds / holdTime.inMilliseconds).clamp(0, 1)),
            const SizedBox(height: 8),
            Text('已收到 ${_hold.length} 个样本'),
          ],
          if (phase == _Phase.shake) ...[
            Text('用力甩！', style: t.headlineMedium),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: (el.inMilliseconds / widget.shakeTime.inMilliseconds).clamp(0, 1)),
            const SizedBox(height: 12),
            Text('最大加速度 ${_accMax.toStringAsFixed(1)} g（最好超过 3 g）'),
            const SizedBox(height: 8),
            for (final (i, n) in ['X', 'Y', 'Z'].indexed) _Coverage(label: '$n 方向', g: _accPeak[i]),
            const SizedBox(height: 8),
            Text('${_data.length} 个样本'),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _cancel, child: const Text('取消')),
          ],
          if (phase == _Phase.zeroWait || phase == _Phase.zeroing) ...[
            Text('系数已写入。握住不动，取零点', style: t.headlineSmall),
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(phase == _Phase.zeroWait ? '3 秒后开始，桨不受力，保持静止' : '正在取零点（2 秒）…'),
          ],
          if (phase == _Phase.result || phase == _Phase.writing || phase == _Phase.done) ..._result(context),
        ],
      ),
    );
  }

  List<Widget> _result(BuildContext context) {
    final f = _fit!;
    final t = Theme.of(context).textTheme;
    final rm = f.removed;
    final good = f.enoughMotion && rm.every((x) => x > 0.2);
    return [
      Text('晃动引起的霍尔波动（µT，交叉检验）', style: t.titleMedium),
      const SizedBox(height: 8),
      Table(
        columnWidths: const {0: IntrinsicColumnWidth()},
        children: [
          const TableRow(children: [Text(''), Text('补偿前'), Text('补偿后'), Text('去掉')]),
          for (final (i, n) in ['X', 'Y', 'Z'].indexed)
            TableRow(
              children: [
                Text('$n  '),
                Text(f.sdBefore[i].toStringAsFixed(0)),
                Text(f.sdAfter[i].toStringAsFixed(0)),
                Text('${(rm[i] * 100).toStringAsFixed(0)} %'),
              ],
            ),
        ],
      ),
      const SizedBox(height: 12),
      Text(
        '加速度范围 ${f.accMin.toStringAsFixed(1)}–${f.accMax.toStringAsFixed(1)} g，用了 ${f.used} 个样本'
        '${f.leftOut > 0 ? '，陀螺到量程上限的 ${f.leftOut} 个样本没用' : ''}',
        style: t.bodySmall,
      ),
      const Text('写入后会自动重新取零点：点按钮后握住不动、不加负载，大约 5 秒。'),
      if (!f.enoughMotion)
        Text('甩得不够用力（加速度变化不到 2 g），建议重来。', style: TextStyle(color: Theme.of(context).colorScheme.error)),
      const SizedBox(height: 8),
      ExpansionTile(
        title: const Text('系数'),
        tilePadding: EdgeInsets.zero,
        children: [
          SelectableText(
            'KA (µT/g)\n${_mat(f.ka, 2)}\nKW (µT per rad/s²)\n${_mat(f.kw, 3)}\n'
            'AREF ${_aref!.map((v) => v.toStringAsFixed(3)).join(' ')} g',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ],
      ),
      if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      const SizedBox(height: 12),
      if (phase == _Phase.done) ...[
        const Text('已写入板子并保存，零点也重新取过了。之后的校准输出和录制 CSV（hall_comp 列）都会扣掉晃动部分。'),
        const SizedBox(height: 12),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('完成')),
      ] else
        Wrap(
          spacing: 8,
          children: [
            FilledButton.icon(
              onPressed: phase == _Phase.writing ? null : _write,
              icon: const Icon(Icons.save),
              label: Text(good ? '写入板子并取零点' : '仍然写入'),
            ),
            OutlinedButton(onPressed: phase == _Phase.writing ? null : _start, child: const Text('重来')),
          ],
        ),
    ];
  }

  static String _mat(List<double> m, int digits) => [
    for (var r = 0; r < 3; r++) [for (var c = 0; c < 3; c++) m[3 * r + c].toStringAsFixed(digits).padLeft(9)].join(' '),
  ].join('\n');
}

class _Step extends StatelessWidget {
  final int n;
  final String text;
  const _Step({required this.n, required this.text});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(radius: 11, child: Text('$n', style: const TextStyle(fontSize: 12))),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// How hard one direction has been shaken so far (peak |a| on that axis).
class _Coverage extends StatelessWidget {
  final String label;
  final double g;
  const _Coverage({required this.label, required this.g});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        SizedBox(width: 56, child: Text(label)),
        Expanded(child: LinearProgressIndicator(value: (g / 3).clamp(0, 1))),
        SizedBox(width: 56, child: Text(' ${g.toStringAsFixed(1)} g')),
      ],
    ),
  );
}
