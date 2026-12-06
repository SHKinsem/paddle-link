import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:paddle_link/paddle_link.dart';
import 'chart.dart';
import 'device_page.dart' show setLandscape;
import 'store.dart';

class PaddleRecordingsPage extends StatefulWidget {
  const PaddleRecordingsPage({super.key});
  @override
  State<PaddleRecordingsPage> createState() => _PaddleRecordingsPageState();
}

class _PaddleRecordingsPageState extends State<PaddleRecordingsPage> {
  List<SavedRecording>? _items;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final l = await RecordingStore.list();
    if (mounted) setState(() => _items = l);
  }

  Future<void> _exportCsv(SavedRecording r) async {
    setState(() => _busy = '正在生成 CSV…');
    try {
      await RecordingStore.exportCsv(r);
    } catch (e) {
      _snack('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _shareRaw(SavedRecording r) async {
    try {
      await RecordingStore.exportRaw(r);
    } catch (e) {
      _snack('导出失败：$e');
    }
  }

  Future<void> _rename(SavedRecording r) async {
    final c = TextEditingController(text: r.title);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('确定')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      await RecordingStore.rename(r, name);
    } catch (e) {
      _snack('重命名失败：$e');
    }
    _reload();
  }

  Future<void> _delete(SavedRecording r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这条录制？'),
        content: Text('${r.title}\n删除后不能恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    await RecordingStore.delete(r);
    _reload();
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('已保存的曲线'),
        actions: [
          if (RecordingStore.canImport)
            TextButton.icon(
              icon: const Icon(Icons.upload_file),
              label: const Text('导入 .pbr'),
              onPressed: () async {
                try {
                  final n = await RecordingStore.pickAndImport();
                  _snack(n == 0 ? '没有导入（要选手机上导出的 .pbr 文件）' : '导入了 $n 条录制');
                } catch (e) {
                  _snack('导入失败：$e');
                }
                _reload();
              },
            ),
        ],
      ),
      body: Column(
        children: [
          if (_busy != null) ...[const LinearProgressIndicator(), Text(_busy!)],
          Expanded(
            child: items == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                ? const Center(child: Text('还没有录制。连上板子后点右上角红点开始录。'))
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final r = items[i];
                      final h = r.header;
                      return ListTile(
                        title: Text(r.title),
                        subtitle: Text(
                          h == null
                              ? '文件头损坏，${_size(r.bytes)}'
                              : '${_date(h.startedAt)}  ${h.config.rateHz} Hz  约 ${(r.approxSamples / math.max(1, h.config.rateHz)).toStringAsFixed(0)} 秒  ${_size(r.bytes)}',
                        ),
                        onTap: h == null
                            ? null
                            : () => Navigator.of(
                                context,
                              ).push(MaterialPageRoute(builder: (_) => PaddleViewerPage(saved: r))),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) => switch (v) {
                            'csv' => _exportCsv(r),
                            'raw' => _shareRaw(r),
                            'rename' => _rename(r),
                            'delete' => _delete(r),
                            _ => null,
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'csv', child: Text(kIsWeb ? '下载 CSV' : '导出 CSV（发到微信/邮箱/文件）')),
                            PopupMenuItem(value: 'raw', child: Text(kIsWeb ? '下载原始文件 .pbr' : '分享原始文件 .pbr')),
                            PopupMenuItem(value: 'rename', child: Text('重命名')),
                            PopupMenuItem(value: 'delete', child: Text('删除')),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

String _size(int b) => b > 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).toStringAsFixed(0)} KB';
String _date(DateTime d) =>
    '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';

// ---------------------------------------------------------------- viewer
class PaddleViewerPage extends StatefulWidget {
  final SavedRecording saved;
  const PaddleViewerPage({super.key, required this.saved});
  @override
  State<PaddleViewerPage> createState() => _PaddleViewerPageState();
}

class _PaddleViewerPageState extends State<PaddleViewerPage> {
  @override
  void dispose() {
    setLandscape(null);
    super.dispose();
  }

  RecordingData? _d;
  Object? _error;
  final _shown = <ChartGroup>{ChartGroup.hall, ChartGroup.acc, ChartGroup.gyro};
  final _hidden = <ChartGroup, Set<int>>{};
  double _t0 = 0, _t1 = 1;
  double _startT0 = 0, _startT1 = 1, _startX = 0;
  bool _zeroHall = false;
  List<double>? _zero;

  @override
  void initState() {
    super.initState();
    RecordingStore.load(widget.saved).then((d) {
      if (!mounted) return;
      setState(() {
        _d = d;
        _t0 = 0;
        _t1 = d.length > 1 ? d.t.last : 1;
        _zero = _firstHallMean(d);
      });
    }, onError: (Object e) => mounted ? setState(() => _error = e) : null);
  }

  /// Mean of the first 0.5 s of Hall data: the zero point for "去零点".
  static List<double>? _firstHallMean(RecordingData d) {
    final sum = [0.0, 0.0, 0.0];
    final n = [0, 0, 0];
    for (var i = 0; i < d.length && d.t[i] <= 0.5; i++) {
      for (var c = 0; c < 3; c++) {
        if (!d.has(c, i)) continue;
        sum[c] += d.rawAt(c, i);
        n[c]++;
      }
    }
    if (n.every((k) => k == 0)) return null;
    return [for (var c = 0; c < 3; c++) n[c] == 0 ? 0.0 : sum[c] / n[c]];
  }

  /// Mean and standard deviation of Hall channel [c] inside the visible time
  /// window: zoom onto a loaded stretch and an unloaded stretch, and the
  /// difference of the means is the signal, σ the noise.
  String _windowStats(RecordingData d, int c) {
    final src = RecordingSource(d, hallZero: _zeroHall ? _zero : null);
    final from = src.lowerBound(_t0), to = src.lowerBound(_t1);
    final st = MeanSd.of([
      for (var i = from; i < to; i++)
        if (src.has(i, c)) src.value(i, c),
    ]);
    if (st == null) return '--';
    return '${st.mean.toStringAsFixed(4)} mT  σ ${(st.sd * 1000).toStringAsFixed(1)} µT';
  }

  static String _tempRange(RecordingData d) {
    double? lo, hi, first, last;
    for (var i = 0; i < d.length; i++) {
      final c = d.tempC(i);
      if (c == null) continue;
      first ??= c;
      last = c;
      if (lo == null || c < lo) lo = c;
      if (hi == null || c > hi) hi = c;
    }
    if (first == null) return '';
    return '霍尔芯片温度 ${first.toStringAsFixed(1)} → ${last!.toStringAsFixed(1)} °C'
        '（范围 ${lo!.toStringAsFixed(1)}–${hi!.toStringAsFixed(1)}）\n';
  }

  double get _total => _d == null || _d!.length < 2 ? 1 : _d!.t.last;

  void _clampView() {
    final span = (_t1 - _t0).clamp(0.01, _total);
    if (_t0 < 0) _t0 = 0;
    _t1 = _t0 + span;
    if (_t1 > _total) {
      _t1 = _total;
      _t0 = _total - span;
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final h = widget.saved.header!;
    // Full-screen curves only on a phone turned sideways, not in a wide browser window.
    final land =
        MediaQuery.orientationOf(context) == Orientation.landscape && MediaQuery.sizeOf(context).shortestSide < 600;
    return Scaffold(
      appBar: land
          ? null
          : AppBar(
              title: Text(widget.saved.title),
              actions: [
                if (!kIsWeb)
                  IconButton(
                    tooltip: '横屏看曲线',
                    icon: const Icon(Icons.screen_rotation),
                    onPressed: () => setLandscape(true),
                  ),
                IconButton(
                  tooltip: '看全部',
                  icon: const Icon(Icons.zoom_out_map),
                  onPressed: d == null
                      ? null
                      : () => setState(() {
                          _t0 = 0;
                          _t1 = _total;
                        }),
                ),
                IconButton(
                  tooltip: kIsWeb ? '下载 CSV' : '导出 CSV',
                  icon: Icon(kIsWeb ? Icons.download : Icons.ios_share),
                  onPressed: () async {
                    try {
                      await RecordingStore.exportCsv(widget.saved);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导出失败：$e')));
                      }
                    }
                  },
                ),
              ],
            ),
      body: _error != null
          ? Center(child: Text('读不了这个文件：$_error'))
          : d == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Column(
                children: [
                  if (!land)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Text(
                        '${_date(h.startedAt)}  ${h.device}  ${h.config.rateHz} Hz  共 ${d.length} 点 '
                        '${d.duration.inMilliseconds / 1000} 秒  丢失 ${d.missing}'
                        '${d.truncated ? '  (文件末尾不完整)' : ''}\n'
                        '霍尔 ±${h.config.hallRangeMt} mT 平均 ${h.config.hallAvg}x，加速度 ±${h.config.accFsG} g，'
                        '角速度 ±${h.config.gyroFsDps} °/s'
                        '${h.config.hasHallOs ? '，霍尔通道 ${h.config.hallAxes.toUpperCase()} 板端平均 ${h.config.hallOsEff}x' : ''}\n'
                        '${_tempRange(d)}'
                        '霍尔图例 = 当前画面内的均值和 σ：放大到加载段和空载段，两段均值相减就是信号',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        for (final g in ChartGroup.all)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              label: Text(g.name),
                              selected: _shown.contains(g),
                              onSelected: (v) => setState(() => v ? _shown.add(g) : _shown.remove(g)),
                            ),
                          ),
                        FilterChip(
                          label: const Text('霍尔去零点'),
                          selected: _zeroHall,
                          onSelected: _zero == null ? null : (v) => setState(() => _zeroHall = v),
                        ),
                        if (land) ...[
                          IconButton(
                            tooltip: '看全部',
                            icon: const Icon(Icons.zoom_out_map),
                            onPressed: () => setState(() {
                              _t0 = 0;
                              _t1 = _total;
                            }),
                          ),
                          IconButton(
                            tooltip: '回到竖屏',
                            icon: const Icon(Icons.stay_current_portrait),
                            onPressed: () => setLandscape(false),
                          ),
                          IconButton(
                            tooltip: '返回',
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (ctx, box) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onScaleStart: (e) {
                          _startT0 = _t0;
                          _startT1 = _t1;
                          _startX = e.localFocalPoint.dx;
                        },
                        onScaleUpdate: (e) => setState(() {
                          final w = math.max(1.0, box.maxWidth - SeriesPainter.leftPad);
                          final span0 = _startT1 - _startT0;
                          final span = (span0 / e.horizontalScale).clamp(0.01, _total);
                          final fx = ((_startX - SeriesPainter.leftPad) / w).clamp(0.0, 1.0);
                          final anchor = _startT0 + fx * span0;
                          final pan = (e.localFocalPoint.dx - _startX) / w * span;
                          _t0 = anchor - fx * span - pan;
                          _t1 = _t0 + span;
                          _clampView();
                        }),
                        child: Column(
                          children: [
                            for (final g in ChartGroup.all.where(_shown.contains))
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
                                  child: Column(
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(left: 52),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: AxisLegend(
                                            group: g,
                                            hidden: _hidden[g] ?? const {},
                                            valueText: g == ChartGroup.hall ? (c) => _windowStats(d, c) : null,
                                            onToggle: (a) => setState(() {
                                              final s = _hidden.putIfAbsent(g, () => {});
                                              s.contains(a) ? s.remove(a) : s.add(a);
                                            }),
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: CustomPaint(
                                          size: Size.infinite,
                                          painter: SeriesPainter(
                                            src: RecordingSource(d, hallZero: _zeroHall ? _zero : null),
                                            group: g,
                                            hiddenAxes: _hidden[g] ?? const {},
                                            t0: _t0,
                                            t1: _t1,
                                            brightness: Theme.of(context).brightness,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (!land)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Text(
                        '双指缩放、单指左右拖动。现在显示 ${_t0.toStringAsFixed(2)}–${_t1.toStringAsFixed(2)} 秒',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
