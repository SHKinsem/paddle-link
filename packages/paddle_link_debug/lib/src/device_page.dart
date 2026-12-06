import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:paddle_link/paddle_link.dart';
import 'chart.dart';
import 'recordings_page.dart';
import 'shake_page.dart';
import 'store.dart';

class PaddleDevicePage extends StatefulWidget {
  final PaddleSession session;
  const PaddleDevicePage({super.key, required this.session});
  @override
  State<PaddleDevicePage> createState() => _PaddleDevicePageState();
}

class _PaddleDevicePageState extends State<PaddleDevicePage> with SingleTickerProviderStateMixin {
  PaddleSession get s => widget.session;
  String? _savedNote;
  final view = LiveViewSettings();
  late final TabController _tabs = TabController(length: 3, vsync: this);

  @override
  void initState() {
    super.initState();
    s.addListener(_changed);
    _tabs.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    s.removeListener(_changed);
    _tabs.dispose();
    unawaited(setLandscape(null));
    super.dispose();
  }

  Future<void> _toggleRecord() async {
    if (s.recording) {
      final f = await s.stopRecording();
      if (f != null && mounted) {
        setState(() => _savedNote = '已保存：${f.uri.pathSegments.last}');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('录制已保存到手机'),
            action: SnackBarAction(
              label: '查看',
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PaddleRecordingsPage())),
            ),
          ),
        );
      }
      return;
    }
    final name = await showDialog<String>(context: context, builder: (_) => const _NameDialog());
    if (name == null) return;
    await s.startRecording(await RecordingStore.dir(), name);
  }

  Widget _recordButton() => IconButton(
    tooltip: s.recording ? '停止录制并保存' : '开始录制（存到手机）',
    icon: Icon(s.recording ? Icons.stop_circle : Icons.fiber_manual_record, color: s.recording ? Colors.red : null),
    onPressed: s.connected ? _toggleRecord : null,
  );

  @override
  Widget build(BuildContext context) {
    final r = s.recorder;
    // Landscape on the curve tab: curves only, full screen.
    if (MediaQuery.orientationOf(context) == Orientation.landscape && _tabs.index == 0) {
      return Scaffold(
        body: SafeArea(
          child: LiveTab(
            session: s,
            view: view,
            landscape: true,
            trailing: [
              if (r != null) Text('● ${_dur(r.elapsed)}', style: const TextStyle(color: Colors.red)),
              _recordButton(),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(s.deviceName),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: '曲线'),
            Tab(text: '参数'),
            Tab(text: '控制台'),
          ],
        ),
        actions: [
          if (r != null)
            Center(
              child: Text(
                '${_dur(r.elapsed)}  ${r.samples} 点',
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
          _recordButton(),
        ],
      ),
      body: Column(
        children: [
          if (!s.connected)
            MaterialBanner(
              content: const Text('蓝牙已断开。返回上一页重新连接；断开前录到的数据已保存。'),
              actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('返回'))],
            ),
          if (s.lastError != null)
            Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.errorContainer,
              padding: const EdgeInsets.all(8),
              child: Text(s.lastError!),
            ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                LiveTab(session: s, view: view, note: _savedNote),
                ParamsTab(session: s),
                ConsoleTab(session: s),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Locks the screen to landscape (true), portrait (false) or lets the phone
/// decide again (null).
Future<void> setLandscape(bool? on) async {
  await SystemChrome.setPreferredOrientations(switch (on) {
    true => const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
    false => const [DeviceOrientation.portraitUp],
    null => const <DeviceOrientation>[],
  });
  await SystemChrome.setEnabledSystemUIMode(on == true ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
}

String _dur(Duration d) => '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

class _NameDialog extends StatefulWidget {
  const _NameDialog();
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final _c = TextEditingController();
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('开始录制'),
    content: TextField(
      controller: _c,
      autofocus: true,
      decoration: const InputDecoration(labelText: '名称（可不填，默认用时间）'),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: () => Navigator.pop(context, _c.text.trim()), child: const Text('开始')),
    ],
  );
}

// ---------------------------------------------------------------- live curves
/// What the curve view shows; shared between portrait and landscape so
/// rotating keeps the choices.
final class LiveViewSettings {
  final shown = <ChartGroup>{ChartGroup.hall, ChartGroup.acc, ChartGroup.gyro};
  final hidden = <ChartGroup, Set<int>>{};
  final yScales = <ChartGroup, YScale>{};
  double window = 5;
  double? pausedAt;

  /// Display low-pass for the Hall curves, approx. -3 dB in Hz (0 = raw).
  double smoothHz = 0;

  /// Which board the curves show: null = the connected one, else a board
  /// heard through it (hub), by slot.
  int? remoteSlot;
}

class LiveTab extends StatefulWidget {
  final PaddleSession session;
  final LiveViewSettings view;
  final String? note;
  final bool landscape;
  final List<Widget> trailing;
  const LiveTab({
    super.key,
    required this.session,
    required this.view,
    this.note,
    this.landscape = false,
    this.trailing = const [],
  });
  @override
  State<LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<LiveTab> with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  static const windows = [1.0, 2.0, 5.0, 10.0, 30.0, 60.0];

  /// How far the view trails the newest sample. Data arrives in bursts (one
  /// BLE packet = several samples), so showing slightly behind lets the
  /// curve scroll at a steady speed instead of jumping per packet.
  static const lag = 0.12;
  final _frame = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double? _displayT;

  PaddleSession get s => widget.session;
  LiveViewSettings get v => widget.view;

  /// The board shown: a node heard through the hub, or null for this board.
  RemoteNode? get _rn => v.remoteSlot == null ? null : s.remotes[v.remoteSlot];
  LiveBuffer get _buf => _rn?.live ?? s.live;
  Scales get _scales => _rn?.scales ?? s.config.scales;
  int get _rate => _rn?.rateHz ?? s.config.rateHz;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
  }

  void _onTick(Duration now) {
    final dt = (now - _lastTick).inMicroseconds / 1e6;
    _lastTick = now;
    final target = _buf.latestT - lag;
    final d = _displayT;
    if (d == null || (target - d).abs() > 0.5 || dt > 0.2) {
      _displayT = target;
    } else {
      // Advance with the wall clock, then pull gently toward the data.
      var next = d + dt;
      next += (target - next) * 0.08;
      final latest = _buf.latestT;
      _displayT = latest < d ? target : next.clamp(d, latest);
    }
    _frame.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  SmoothedSource _source() => SmoothedSource(
    LiveSource(_buf, _scales, _rn == null ? s.hallZero : null),
    Smoothing.boxcarLength(_rate, v.smoothHz),
  );

  String _latest(int c) {
    final b = _buf;
    if (b.length == 0) return '--';
    final i = b.length - 1;
    if (!b.has(i, c >= 12 ? 3 : c)) return '关';
    final src = _source();
    final val = src.value(i, c);
    if (c < 3) {
      // Bench noise readout: standard deviation over the last second (after
      // the display smoothing), in µT. At rest this is the noise floor.
      final st = src.recentStats(c);
      final sd = st == null ? '' : '  σ ${(st.sd * 1000).toStringAsFixed(st.sd < 0.01 ? 1 : 0)} µT';
      return '${val.toStringAsFixed(3)}$sd';
    }
    return val.toStringAsFixed(
      c < 3
          ? 3
          : c < 6 || c >= 12
          ? 3
          : 1,
    );
  }

  void _resetScales() {
    for (final y in v.yScales.values) {
      y.reset();
    }
  }

  Widget _chips() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final g in ChartGroup.all)
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: FilterChip(
            label: Text(g.name),
            visualDensity: widget.landscape ? VisualDensity.compact : null,
            selected: v.shown.contains(g),
            onSelected: (on) => setState(() => on ? v.shown.add(g) : v.shown.remove(g)),
          ),
        ),
    ],
  );

  List<Widget> _controls() => [
    DropdownButton<double>(
      value: v.window,
      items: [for (final w in windows) DropdownMenuItem(value: w, child: Text('${w.toStringAsFixed(0)} 秒'))],
      onChanged: (w) => setState(() {
        v.window = w!;
        _resetScales();
      }),
    ),
    const SizedBox(width: 4),
    DropdownButton<double>(
      value: v.smoothHz,
      items: [
        for (final hz in Smoothing.cutoffsHz)
          DropdownMenuItem(value: hz, child: Text(hz == 0 ? '霍尔原始' : '霍尔平滑 ${hz.toStringAsFixed(0)} Hz')),
      ],
      onChanged: (hz) => setState(() {
        v.smoothHz = hz!;
        v.yScales[ChartGroup.hall]?.reset();
      }),
    ),
    IconButton(
      tooltip: v.pausedAt == null ? '暂停画面（数据照收）' : '继续',
      icon: Icon(v.pausedAt == null ? Icons.pause : Icons.play_arrow),
      onPressed: () => setState(() => v.pausedAt = v.pausedAt == null ? _displayT ?? _buf.latestT : null),
    ),
    if (s.remotes.isNotEmpty)
      DropdownButton<int?>(
        value: s.remotes.containsKey(v.remoteSlot) ? v.remoteSlot : null,
        items: [
          const DropdownMenuItem(value: null, child: Text('本板')),
          for (final r in (s.remotes.values.toList()..sort((a, b) => a.slot.compareTo(b.slot))))
            DropdownMenuItem(value: r.slot, child: Text('${r.slot}号 ${r.name.replaceFirst('PADDLE-NODE-', '')}')),
        ],
        onChanged: (slot) => setState(() {
          v.remoteSlot = slot;
          v.pausedAt = null;
          _displayT = null;
          _resetScales();
        }),
      ),
    if (_rn == null)
      IconButton(
        tooltip: s.hallZero == null ? '霍尔去零点' : '恢复霍尔原值',
        icon: Icon(s.hallZero == null ? Icons.exposure_zero : Icons.undo),
        onPressed: () {
          if (s.hallZero != null) {
            s.clearHallZero();
          } else if (!s.zeroHall()) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('还没有霍尔数据，无法去零点')));
          }
          v.yScales[ChartGroup.hall]?.reset();
        },
      ),
    IconButton(
      tooltip: widget.landscape ? '回到竖屏' : '横屏看曲线',
      icon: Icon(widget.landscape ? Icons.stay_current_portrait : Icons.screen_rotation),
      onPressed: () => setLandscape(!widget.landscape),
    ),
  ];

  Widget _charts() {
    final groups = ChartGroup.all.where(v.shown.contains).toList();
    if (groups.isEmpty) return const Center(child: Text('选一个通道组来显示曲线'));
    return Column(
      children: [
        for (final g in groups)
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(4, widget.landscape ? 0 : 2, 8, widget.landscape ? 0 : 2),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 52),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ValueListenableBuilder(
                        valueListenable: _frame,
                        builder: (_, _, _) => AxisLegend(
                          group: g,
                          hidden: v.hidden[g] ?? const {},
                          valueText: _latest,
                          onToggle: (a) => setState(() {
                            final h = v.hidden.putIfAbsent(g, () => {});
                            h.contains(a) ? h.remove(a) : h.add(a);
                            v.yScales[g]?.reset();
                          }),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: RepaintBoundary(
                      child: CustomPaint(size: Size.infinite, painter: _LivePainter(this, g)),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final st = s.stats;
    final theme = Theme.of(context);
    final status = DefaultTextStyle(
      style: theme.textTheme.bodySmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      child: Wrap(
        spacing: 14,
        runSpacing: 2,
        children: [
          if (_rn case final r?) ...[
            Text('${r.name}（经中枢）'),
            Text('${r.rateHz} Hz'),
            Text('手机收到 ${r.rxRate.toStringAsFixed(0)}/s'),
            Text('丢失 ${r.gaps.missing}', style: r.gaps.missing > 0 ? TextStyle(color: theme.colorScheme.error) : null),
            if (r.info?.batMv != null) Text('电池 ${(r.info!.batMv! / 1000).toStringAsFixed(2)} V'),
            if (r.info?.rssi != null) Text('信号 ${r.info!.rssi} dBm'),
          ] else ...[
            Text('设定 ${s.config.rateHz} Hz'),
            Text('手机收到 ${s.rxRate.toStringAsFixed(0)}/s'),
            Text('丢失 ${s.gaps.missing}', style: s.gaps.missing > 0 ? TextStyle(color: theme.colorScheme.error) : null),
          ],
          if (_rn == null && s.remotes.isNotEmpty) Text('中枢收到 ${s.remotes.length} 块板'),
          if (!widget.landscape && st != null) Text('MTU ${st.mtu}  间隔 ${st.intervalMs.toStringAsFixed(1)} ms'),
          if (st != null && (st.ringDrops > 0 || st.notifyFail > 0))
            Text('板端丢 ${st.ringDrops}  发送失败 ${st.notifyFail}', style: TextStyle(color: theme.colorScheme.error)),
          if (_rn == null && s.hallZero != null) const Text('霍尔已去零点'),
          if (_rn == null && s.calibration != null && s.latestOutputs != null)
            Text(
              '校准输出 ${[for (final (i, n) in s.calibration!.outputNames.indexed) '$n ${s.latestOutputs![i].toStringAsPrecision(3)}'].join('  ')}'
              '${s.calibration!.unit.isEmpty ? '' : ' ${s.calibration!.unit}'}',
            ),
          if (_buf.length > 0 && _buf.tempC(_buf.length - 1) != null)
            ValueListenableBuilder(
              valueListenable: _frame,
              builder: (_, _, _) {
                final tc = _buf.length > 0 ? _buf.tempC(_buf.length - 1) : null;
                return Text(tc == null ? '' : '霍尔芯片 ${tc.toStringAsFixed(1)} °C');
              },
            ),
          if (!widget.landscape && widget.note != null) Text(widget.note!),
        ],
      ),
    );
    if (widget.landscape) {
      return Column(
        children: [
          SizedBox(
            height: 44,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  _chips(),
                  const SizedBox(width: 8),
                  ..._controls(),
                  const SizedBox(width: 8),
                  status,
                  const SizedBox(width: 8),
                  ...widget.trailing,
                ],
              ),
            ),
          ),
          Expanded(child: _charts()),
        ],
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Align(alignment: Alignment.centerLeft, child: status),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _chips(),
        ),
        Expanded(child: _charts()),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: _controls()),
          ),
        ),
      ],
    );
  }
}

class _LivePainter extends CustomPainter {
  final _LiveTabState st;
  final ChartGroup group;
  _LivePainter(this.st, this.group) : super(repaint: st._frame);

  @override
  void paint(Canvas canvas, Size size) {
    final v = st.v;
    final t1 = v.pausedAt ?? st._displayT ?? st._buf.latestT;
    final t0 = t1 - v.window;
    SeriesPainter(
      src: st._source(),
      group: group,
      hiddenAxes: v.hidden[group] ?? const {},
      t0: t0,
      t1: t1 <= t0 ? t0 + 1 : t1,
      brightness: Theme.of(st.context).brightness,
      yScale: v.yScales.putIfAbsent(group, YScale.new),
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _LivePainter old) => true;
}

// ---------------------------------------------------------------- parameters
class ParamsTab extends StatelessWidget {
  final PaddleSession session;
  const ParamsTab({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    final s = session;
    final c = s.config;
    final locked = s.busy || !s.connected || s.recording;
    final st = s.stats;
    Widget choice<T>(
      String title,
      String? sub,
      List<T> values,
      T current,
      String Function(T) label,
      Future<bool> Function(T) set, {
      bool enabled = true,
    }) => ListTile(
      title: Text(title),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sub != null) Text(sub, style: Theme.of(context).textTheme.bodySmall),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final v in values)
                  ChoiceChip(
                    label: Text(label(v)),
                    selected: v == current,
                    onSelected: locked || !enabled || v == current ? null : (_) => set(v),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    Widget sw(String title, String? sub, bool v, Future<bool> Function(bool) set) => SwitchListTile(
      title: Text(title),
      subtitle: sub == null ? null : Text(sub),
      value: v,
      onChanged: locked ? null : set,
    );
    Widget header(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        t,
        style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold),
      ),
    );

    return ListView(
      children: [
        if (s.recording) const ListTile(leading: Icon(Icons.lock), title: Text('录制中，参数已锁定。停止录制后再改。')),
        if (s.busy) const LinearProgressIndicator(),
        if (s.node != null || s.calSummary != null) ...NodeSection.build(context, s, header, locked),
        if (s.isHub || s.remotes.isNotEmpty) ...[
          header('中枢收到的板子'),
          if (s.remotes.isEmpty)
            const ListTile(dense: true, title: Text('还没收到别的板子的数据'), subtitle: Text('另一块板设成 role node 并对上这块中枢后会出现在这里')),
          for (final r in (s.remotes.values.toList()..sort((a, b) => a.slot.compareTo(b.slot))))
            ListTile(
              dense: true,
              leading: Icon(r.info == null || r.info!.healthOk ? Icons.sensors : Icons.error_outline),
              title: Text('${r.slot}号  ${r.name}'),
              subtitle: Text(
                '收到 ${r.rxRate.toStringAsFixed(0)}/s（设定 ${r.rateHz} Hz），手机端丢 ${r.gaps.missing}'
                '${r.info == null ? '' : '，链路丢 ${r.info!.lost}，信号 ${r.info!.rssi ?? '-'} dBm'}'
                '${r.info?.batMv == null ? '' : '\n电池 ${(r.info!.batMv! / 1000).toStringAsFixed(2)} V'}'
                '${r.info?.charging == true ? '（充电中）' : ''}'
                '${r.info?.tempC == null ? '' : '，霍尔芯片 ${r.info!.tempC!.toStringAsFixed(1)} °C'}'
                '${r.info?.hasCal == true ? '，有校准' : ''}',
              ),
            ),
          if (s.remoteBadPackets > 0) ListTile(dense: true, title: Text('解不开的转发包 ${s.remoteBadPackets} 个')),
        ],
        header('采样'),
        choice('采样频率', '霍尔 + IMU + 磁力计一起采；实测 1000 Hz 也 0 丢包', PaddleConfig.rates, c.rateHz, (v) => '$v Hz', s.setRate),
        sw('省电定时 (eco)', '只用系统节拍，抖动约 1 ms，测功耗时用', c.ecoTiming, s.setTiming),
        sw('采集', '关掉后板子停采样', c.acqOn, s.setAcq),
        sw('蓝牙推送数据', '关掉后不再发曲线数据', c.streamOn, s.setStream),
        header('传感器开关'),
        sw('霍尔 TMAG5170', null, c.hallOn, (v) => s.setSensor('hall', v)),
        sw('IMU LSM6DSO（加速度 + 角速度）', null, c.imuOn, (v) => s.setSensor('imu', v)),
        sw('磁力计 LIS2MDL', '硬件最高 100 Hz，更高采样率时是重复值', c.magOn, (v) => s.setSensor('mag', v)),
        sw('NOR Flash 唤醒', '关掉 = 深度休眠，省电', c.norOn, (v) => s.setSensor('nor', v)),
        header('量程与滤波'),
        if (!c.hasRanges)
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('板子上的固件太旧（paddle_bench 0.1），量程不能改'),
            subtitle: Text('刷 paddle_bench 0.2 后这里就能用。曲线按 0.1 的固定量程换算。'),
          ),
        choice(
          '霍尔平均次数（芯片内）',
          '推荐 32x：噪声约为 4x 的 1/2.8；200 Hz 以下采样不吃亏',
          PaddleConfig.hallAvgs,
          c.hallAvg,
          (v) => '${v}x',
          s.setHallAvg,
          enabled: c.hasRanges,
        ),
        choice(
          '霍尔通道',
          c.hasHallOs ? '只开有信号的轴，转换更快，板端平均能多读几次；关掉的轴曲线为空' : '需要 paddle_bench 0.3',
          PaddleConfig.hallAxesChoices,
          c.hallAxes,
          (v) => v.toUpperCase(),
          s.setHallAxes,
          enabled: c.hasHallOs,
        ),
        choice(
          '板端多次读取平均',
          c.hasHallOs ? '每个输出点读霍尔 N 次取平均（采样频率 × N ≤ 1000 Hz），当前实际 ${c.hallOsEff} 次' : '需要 paddle_bench 0.3',
          PaddleConfig.hallOss,
          c.hallOs,
          (v) => '${v}x',
          s.setHallOs,
          enabled: c.hasHallOs,
        ),
        choice(
          '磁铁温度补偿（芯片内）',
          c.hasTempco ? '钕铁硼选 NdFeB（0.12 %/°C），芯片按自己的温度修正磁场读数' : '需要 paddle_bench 0.3',
          PaddleConfig.hallTempcos,
          c.hallTempco,
          (v) => const {'off': '关', 'ndfeb': 'NdFeB', 'smco': 'SmCo', 'ferrite': '铁氧体'}[v] ?? v,
          s.setHallTempco,
          enabled: c.hasTempco,
        ),
        if (c.hasTempco) sw('每个点带芯片温度', '录进数据，事后可以做温度修正（连上时自动打开）', c.xtemp, s.setXtemp),
        choice(
          '霍尔量程',
          '按 TMAG5170A2 换算；量程越小分辨率越高，超量程会削顶',
          PaddleConfig.hallRanges,
          c.hallRangeMt,
          (v) => '±$v mT',
          s.setHallRange,
          enabled: c.hasRanges,
        ),
        choice(
          '加速度量程',
          s.node?.isDso32 == true ? 'LSM6DSO32' : null,
          s.node?.isDso32 == true ? PaddleConfig.accRangesDso32 : PaddleConfig.accRanges,
          c.accFsG,
          (v) => '±$v g',
          s.setAccFs,
          enabled: c.hasRanges,
        ),
        choice(
          '角速度量程',
          null,
          PaddleConfig.gyroRanges,
          c.gyroFsDps,
          (v) => '±$v °/s',
          s.setGyroFs,
          enabled: c.hasRanges,
        ),
        choice(
          'IMU 输出频率',
          '采样频率高于它时会出现重复值',
          PaddleConfig.imuOdrs,
          c.imuOdrHz,
          (v) => '$v Hz',
          s.setImuOdr,
          enabled: c.hasRanges,
        ),
        header('总线与蓝牙'),
        choice(
          'SPI 时钟',
          null,
          PaddleConfig.spiKhzChoices,
          c.spiKhz,
          (v) => v >= 1000 ? '${v ~/ 1000} MHz' : '$v kHz',
          s.setSpi,
        ),
        choice('发射功率', null, const [-20, -8, -4, 0, 4, 8], c.txDbm, (v) => '$v dBm', s.setTx),
        header('其他'),
        if (s.hasRgb) RgbControl(session: s),
        ListTile(
          title: const Text('XIAO 板载指示灯'),
          subtitle: Wrap(
            spacing: 6,
            children: [
              for (final (k, n) in const [('off', '关'), ('red', '红'), ('green', '绿'), ('blue', '蓝'), ('white', '白')])
                ActionChip(label: Text(n), onPressed: s.busy || !s.connected ? null : () => s.setLed(k)),
            ],
          ),
        ),
        const DecodeBenchTile(),
        ListTile(
          title: const Text('重新读取参数'),
          trailing: const Icon(Icons.refresh),
          onTap: s.busy ? null : s.refreshConfig,
        ),
        ListTile(
          title: const Text('清零板端统计'),
          trailing: const Icon(Icons.restart_alt),
          onTap: locked ? null : s.resetStats,
        ),
        header('板子状态'),
        ListTile(
          dense: true,
          title: Text('${c.firmware}，USB 供电：${c.usbPowered ? '是' : '否'}，上次配置：${c.lastApplyOk ? '正常' : '失败'}'),
          subtitle: st == null
              ? const Text('等待统计…')
              : Text(
                  '已采 ${st.frames} 帧，迟到 ${st.late} 次（最大 ${st.maxLateUs} µs）\n'
                  '单次采集 平均 ${st.avgAcqUs} µs / 最大 ${st.maxAcqUs} µs\n'
                  '板端环形缓冲丢 ${st.ringDrops}，发送失败 ${st.notifyFail}，霍尔 CRC 错 ${st.hallCrcErr}\n'
                  '已发送 ${st.sentSamples} 点，运行 ${st.uptimeMs ~/ 1000} 秒',
                ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}

// ---------------------------------------------------------------- console
class ConsoleTab extends StatefulWidget {
  final PaddleSession session;
  const ConsoleTab({super.key, required this.session});
  @override
  State<ConsoleTab> createState() => _ConsoleTabState();
}

class _ConsoleTabState extends State<ConsoleTab> {
  final _c = TextEditingController();

  void _send() {
    final t = _c.text.trim();
    if (t.isEmpty) return;
    _c.clear();
    widget.session.rawCommand(t);
  }

  @override
  Widget build(BuildContext context) {
    final log = widget.session.log;
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.all(8),
            itemCount: log.length,
            itemBuilder: (_, i) =>
                Text(log[log.length - 1 - i], style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _c,
                  decoration: const InputDecoration(hintText: '命令，例如 help、status', isDense: true),
                  onSubmitted: (_) => _send(),
                ),
              ),
              IconButton(icon: const Icon(Icons.send), onPressed: _send),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- paddle_node

/// Node health, saved settings and calibration (paddle_node 0.4+).
abstract final class NodeSection {
  static List<Widget> build(BuildContext context, PaddleSession s, Widget Function(String) header, bool locked) {
    final n = s.node;
    final cs = s.calSummary;
    final cal = s.calibration;
    final err = TextStyle(color: Theme.of(context).colorScheme.error);
    String ok(bool v) => v ? '正常' : '故障';
    return [
      header('节点（paddle_node）'),
      if (n != null)
        ListTile(
          dense: true,
          leading: Icon(n.healthOk ? Icons.check_circle_outline : Icons.error_outline),
          title: Text('自检${ok(n.healthOk)}：IMU ${ok(n.imuOk)}，霍尔 ${ok(n.hallOk)}', style: n.healthOk ? null : err),
          subtitle: Text(
            '${n.name}，第 ${n.boots} 次开机，自检 ${n.checks} 次 / 异常 ${n.bad} 次 / 重新初始化 ${n.reinits} 次'
            '${n.tempC == null ? '' : '，霍尔芯片 ${n.tempC!.toStringAsFixed(1)} °C'}',
          ),
        ),
      if (n != null)
        ListTile(
          dense: true,
          title: Text(n.settingsSaved ? '当前参数已存为开机默认' : '板子用的是出厂默认参数（改过的参数断电会丢）'),
          subtitle: Wrap(
            spacing: 8,
            children: [
              ActionChip(label: const Text('把当前参数存为开机默认'), onPressed: locked ? null : s.saveSettings),
              ActionChip(
                label: const Text('恢复出厂默认'),
                onPressed: locked
                    ? null
                    : () async {
                        if (await _confirm(context, '恢复出厂默认参数？', '板子上保存的参数会被删除（校准不受影响）。')) {
                          await s.restoreDefaults();
                        }
                      },
              ),
            ],
          ),
        ),
      if (s.power != null)
        ListTile(
          dense: true,
          leading: Icon(s.power!.charging ? Icons.battery_charging_full : Icons.battery_std),
          title: Text(
            s.power!.noBattery
                ? '没有电池（USB 供电）'
                : s.power!.volts == null
                ? '电池还没读到'
                : '电池 ${s.power!.volts!.toStringAsFixed(2)} V，约 ${s.power!.percent}%${s.power!.charging ? '，充电中' : ''}',
          ),
          subtitle: Text(
            [
              for (final e in s.power!.ntcC.entries)
                '${e.key == 'cell'
                        ? '电池'
                        : e.key == 'mag'
                        ? '磁铁侧'
                        : e.key} 温度 '
                    '${e.value == null ? (s.power!.ntcNotes[e.key] == 'not fitted' ? '未焊' : s.power!.ntcNotes[e.key]) : '${e.value!.toStringAsFixed(1)} °C'}',
            ].join('，'),
          ),
        ),
      if (n?.imuPart != null)
        ListTile(
          dense: true,
          title: Text(
            'IMU 型号 ${n!.imuPart == 'lsm6dso32' ? 'LSM6DSO32' : 'LSM6DSO'}（${switch (n.imuPartHow) {
              'detected' => '自动识别',
              'saved' => '已保存的设置',
              'set' => '手动设置',
              _ => '默认假设',
            }}）',
          ),
        ),
      if (s.link != null)
        ListTile(
          dense: true,
          title: Text(switch (s.link!.role) {
            'hub' => '板间无线：本板是主站（hub）',
            'node' => '板间无线：本板是从站（node），${s.link!.locked ? '已同步' : '正在找主站'}',
            _ => '板间无线：关',
          }),
          subtitle: s.link!.role == 'off' ? null : Text(s.link!.line),
        ),
      if (cs != null && !cs.valid)
        const ListTile(
          dense: true,
          leading: Icon(Icons.info_outline),
          title: Text('板子上还没有校准'),
          subtitle: Text('用电脑上的 pc/node_cal.py 写入校准后，这里会显示校准输出，也能现场取零点。'),
        ),
      if (cs != null && cs.valid)
        ListTile(
          dense: true,
          leading: const Icon(Icons.tune),
          title: Text('校准 ${cs.id}：输出 ${cs.outputs.join(' / ')}${cs.unit.isEmpty ? '' : '（${cs.unit}）'}'),
          subtitle: Text(
            cal == null
                ? '参考温度 ${cs.tref.toStringAsFixed(2)} °C（系数还没读到）'
                : '零点 B0 ${cal.b0.map((v) => v.toStringAsFixed(1)).join(' / ')} µT，'
                      '参考温度 ${cal.tref.toStringAsFixed(2)} °C\n'
                      '${[for (final i in cal.usedRows) '${cal.names[i].isEmpty ? 'out${i + 1}' : cal.names[i]} = '
                            '${cal.m[3 * i].toStringAsPrecision(4)}·Bx + ${cal.m[3 * i + 1].toStringAsPrecision(4)}·By + '
                            '${cal.m[3 * i + 2].toStringAsPrecision(4)}·Bz'].join('\n')}',
          ),
          isThreeLine: cal != null,
        ),
      if (cs != null && cs.valid)
        ListTile(
          dense: true,
          subtitle: Wrap(
            spacing: 8,
            children: [
              ActionChip(
                avatar: const Icon(Icons.adjust, size: 18),
                label: const Text('现场取零点'),
                onPressed: locked || s.config.hallAxes != 'xyz' || !s.config.hallOn
                    ? null
                    : () async {
                        if (!await _confirm(context, '现场取零点', '桨不受力、保持静止 2 秒。板子取这 2 秒的平均磁场作为新零点，并记下当前芯片温度，然后保存。')) {
                          return;
                        }
                        final done = await s.calZero();
                        if (context.mounted) {
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text(done ? '零点已更新并保存' : '取零点失败：${s.lastError ?? ''}')));
                        }
                      },
              ),
              ActionChip(label: const Text('重新读取校准'), onPressed: locked ? null : s.refreshCalibration),
            ],
          ),
        ),
      if (n != null)
        ListTile(
          dense: true,
          leading: const Icon(Icons.vibration),
          title: Text(cal != null && cal.hasShake ? '晃动补偿：已开启' : '晃动补偿：没有'),
          subtitle: Text(
            cal != null && cal.hasShake
                ? '霍尔读数实时扣掉甩动造成的部分（Z 每 g ${_perG(cal.ka, 2)} µT）'
                : '空桨甩 20 秒，测出甩动对霍尔读数的影响并写进板子（需要节点固件 0.7.6+）',
          ),
          trailing: TextButton(
            onPressed: locked
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ShakeCalPage(session: s))),
            child: const Text('晃动校准'),
          ),
        ),
      if (cs != null && cs.valid && (s.config.hallAxes != 'xyz' || !s.config.hallOn))
        ListTile(dense: true, title: Text('取零点需要霍尔开启且三轴都转换（hallaxes xyz）', style: err)),
    ];
  }

  /// Size of one Hall row of KA (µT per g of acceleration in any direction).
  static String _perG(List<double> ka, int row) =>
      math.sqrt([for (var j = 0; j < 3; j++) ka[3 * row + j] * ka[3 * row + j]].reduce((a, b) => a + b)).toStringAsFixed(0);

  static Future<bool> _confirm(BuildContext context, String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('确定')),
          ],
        ),
      ) ??
      false;
}

// ---------------------------------------------------------------- RGB chain

/// Colour and brightness for the RGB LED chain (paddle_node `rgb`). Starts
/// very dim on purpose: these LEDs sit next to the Hall sensor.
class RgbControl extends StatefulWidget {
  final PaddleSession session;
  const RgbControl({super.key, required this.session});

  /// Brightness steps: label and the brightest channel's value (0..255).
  static const levels = [('很暗', 3), ('暗', 10), ('中', 40), ('亮', 120), ('最亮', 255)];
  static const colors = [
    ('红', RgbColor(255, 0, 0)),
    ('绿', RgbColor(0, 255, 0)),
    ('蓝', RgbColor(0, 0, 255)),
    ('白', RgbColor(255, 255, 255)),
    ('黄', RgbColor(255, 160, 0)),
    ('青', RgbColor(0, 255, 255)),
    ('紫', RgbColor(255, 0, 255)),
  ];

  @override
  State<RgbControl> createState() => _RgbControlState();
}

class _RgbControlState extends State<RgbControl> {
  int _level = RgbControl.levels.first.$2;
  RgbColor? _base; // null = off

  PaddleSession get s => widget.session;

  Future<void> _apply(RgbColor? base, int level) async {
    setState(() {
      _base = base;
      _level = level;
    });
    await s.setRgb(base == null ? const RgbColor(0, 0, 0) : RgbColor.scaled(base, level));
  }

  @override
  Widget build(BuildContext context) {
    final busy = s.busy || !s.connected;
    final on = _base != null && s.rgb != null && !s.rgb!.isOff;
    final shown = _base == null ? null : RgbColor.scaled(_base!, _level);
    return ListTile(
      title: Row(
        children: [
          const Text('RGB 灯'),
          const SizedBox(width: 8),
          if (on && shown != null)
            Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Color.fromARGB(255, _base!.r, _base!.g, _base!.b),
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
            ),
          if (on && shown != null) Text('  rgb $shown', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              ChoiceChip(label: const Text('关'), selected: !on, onSelected: busy ? null : (_) => _apply(null, _level)),
              for (final (name, c) in RgbControl.colors)
                ChoiceChip(
                  avatar: CircleAvatar(backgroundColor: Color.fromARGB(255, c.r, c.g, c.b), radius: 6),
                  label: Text(name),
                  selected: on && _base == c,
                  onSelected: busy ? null : (_) => _apply(c, _level),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text('亮度（默认很暗，灯就在霍尔芯片旁边）', style: Theme.of(context).textTheme.bodySmall),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final (name, v) in RgbControl.levels)
                ChoiceChip(
                  label: Text(name),
                  selected: _level == v,
                  onSelected: busy ? null : (_) => _base == null ? setState(() => _level = v) : _apply(_base, v),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- decode speed

/// Runs the hub-stream decoder on this phone: 22 boards × 100 Hz.
class DecodeBenchTile extends StatefulWidget {
  const DecodeBenchTile({super.key});
  @override
  State<DecodeBenchTile> createState() => _DecodeBenchTileState();
}

class _DecodeBenchTileState extends State<DecodeBenchTile> {
  String? _result;
  bool _running = false;

  Future<void> _run() async {
    setState(() => _running = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    PackBenchResult.run(seconds: 2); // warm-up
    const secs = 60.0;
    final r = PackBenchResult.run(nodes: 22, rateHz: 100, seconds: secs);
    if (!mounted) return;
    setState(() {
      _running = false;
      _result =
          '22 块板 × 100 Hz × ${secs.toStringAsFixed(0)} 秒 = ${r.samples} 个样本，解码用 ${r.elapsed.inMilliseconds} ms：'
          '每个样本 ${r.nsPerSample.toStringAsFixed(0)} ns，实时解码占一个 CPU 核的 '
          '${(r.cpuShare(secs) * 100).toStringAsFixed(3)}%（压缩后平均 ${r.bytesPerSample.toStringAsFixed(1)} 字节/样本）';
    });
  }

  @override
  Widget build(BuildContext context) => ListTile(
    title: const Text('手机解码速度测试'),
    subtitle: Text(_result ?? '测中枢压缩数据在这台手机上的解码速度（22 块板 × 100 Hz）'),
    trailing: _running
        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
        : const Icon(Icons.speed),
    onTap: _running ? null : _run,
  );
}
