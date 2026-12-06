import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'util.dart';
import 'config.dart';
import 'console.dart';
import 'hub.dart';
import 'live.dart';
import 'node.dart';
import 'protocol.dart';
import 'reading.dart';
import 'recording.dart';
import 'shake.dart';
import 'transport.dart';

/// One connected board: data streams, parameters, calibration, phone-side
/// recording. Pure state + logic; widgets only render it.
///
/// For a product app the useful parts are [readings] (physical units and
/// calibrated outputs), [samples] (raw), [config] / [node] / [calibration],
/// the typed setters and [calZero]. Listeners are notified at most 10 times
/// a second; the streams carry every sample.
final class PaddleSession extends ChangeNotifier {
  final PaddleTransport transport;
  final String deviceName;
  final PaddleConsole console;
  final LiveBuffer live = LiveBuffer(60000);
  final WrappingSequenceTracker gaps = WrappingSequenceTracker();
  final Duration statsPeriod;

  PaddleConfig config = const PaddleConfig();

  /// paddle_node only: health, boot count, settings saved ([NodeStatus]).
  NodeStatus? node;

  /// paddle_node 0.4.1+: battery, charger and carrier thermistors.
  PowerStatus? power;

  /// paddle_node 0.5+: board-to-board radio link role and state.
  LinkStatus? link;

  /// Boards heard through this hub (paddle_node `role hub`), by slot. Filled
  /// from the forwarded stream; names, rates and ranges come from polling
  /// `remote` every [remotePeriod].
  final Map<int, RemoteNode> remotes = {};
  int remoteBadPackets = 0;
  final Duration remotePeriod;

  /// What the RGB LED chain was last set to from this session (the board
  /// does not report it); null = not touched yet.
  RgbColor? rgb;

  /// paddle_node only: the active calibration as named in `status`.
  CalSummary? calSummary;

  /// paddle_node only: the active calibration's numbers (from `cal show`);
  /// [readings] carry outputs computed with it.
  PaddleCalibration? calibration;

  /// Calibrated outputs of the newest sample that had all Hall axes.
  List<double>? latestOutputs;
  PaddleStats? stats;
  bool connected = true, busy = false;
  String? lastError;

  /// Console traffic for the console panel (newest last, capped).
  final List<String> log = [];

  /// Samples per second actually received (updated once a second).
  double rxRate = 0;
  int received = 0, badPackets = 0;

  /// Hall baseline (raw counts) subtracted in the live view when set.
  List<double>? hallZero;

  RecordingWriter? recorder;

  final _samples = StreamController<PaddleSample>.broadcast();
  final _readings = StreamController<PaddleReading>.broadcast();
  final _remoteReadings = StreamController<RemoteReading>.broadcast();
  StreamSubscription<Uint8List>? _remoteSub;

  /// Every sample forwarded by a hub, in physical units (no calibration:
  /// the hub does not pass the nodes' calibrations on).
  Stream<RemoteReading> get remoteReadings => _remoteReadings.stream;

  /// Whether the board is a hub (its `link` line says so).
  bool get isHub => link?.role == 'hub';
  final BoardClock _clock = BoardClock();
  final AngularAccel _dw = AngularAccel();

  /// Every decoded sample, raw counts, in arrival order.
  Stream<PaddleSample> get samples => _samples.stream;

  /// Every sample in physical units with calibrated outputs (see
  /// [PaddleReading]). Units follow [config]; a range change applies from
  /// the next sample on.
  Stream<PaddleReading> get readings => _readings.stream;

  /// Firmware family, from the `fw` field once [start] has read it.
  PaddleBoardKind get kind {
    final k = PaddleBoardKind.fromFirmware(config.firmware);
    return k == PaddleBoardKind.unknown ? PaddleBoardKind.fromName(deviceName) : k;
  }

  StreamSubscription<Uint8List>? _dataSub;
  StreamSubscription<String>? _lineSub;
  Timer? _tick;
  int _rxInWindow = 0;
  final Stopwatch _rxClock = Stopwatch()..start();
  bool _dirty = false;

  PaddleSession(
    this.transport, {
    required this.deviceName,
    this.statsPeriod = const Duration(seconds: 1),
    this.remotePeriod = const Duration(seconds: 2),
  }) : console = PaddleConsole(transport) {
    _dataSub = transport.data.listen(_onData);
    final t = transport;
    if (t is PaddleHubTransport) _remoteSub = t.remote.listen(_onRemote);
    _lineSub = console.lines.listen((l) {
      if (!_quiet) _log('← $l');
    });
    transport.disconnected.then((_) {
      connected = false;
      _stopRecordingQuietly();
      notifyListeners();
    });
    _tick = Timer.periodic(const Duration(milliseconds: 100), (_) => _onTick());
  }

  /// Reads the board's configuration; call once after connecting.
  Future<void> start() async {
    await refreshConfig();
    // paddle_bench 0.3: have the chip temperature sent with every sample, so
    // recordings carry what temperature compensation needs.
    if (connected && config.hasTempco && !config.xtemp) await command('xtemp on');
    if (connected && calSummary != null) await refreshCalibration();
    if (connected && isHub) await refreshRemotes();
    await _pollStats();
  }

  void _log(String l) {
    log.add(l);
    if (log.length > 300) log.removeRange(0, log.length - 300);
    _dirty = true;
  }

  void _onData(Uint8List p) {
    final List<PaddleSample> s;
    try {
      s = PaddlePacket.decode(p);
    } on PaddleFormatException {
      badPackets++;
      return;
    }
    recorder?.add(p);
    final wantSamples = _samples.hasListener, wantReadings = _readings.hasListener;
    final scales = config.scales;
    for (final x in s) {
      gaps.accept(x.seq);
      live.add(x);
      final tUs = _clock.toMicros(x.tUs);
      final dw = _dw.next(x, tUs, scales);
      if (wantSamples) _samples.add(x);
      if (wantReadings) _readings.add(PaddleReading.of(x, tUs, scales, calibration, dwRad: dw));
      final cal = calibration;
      if (cal != null && identical(x, s.last)) {
        latestOutputs = cal.applySample(x, scales.hallRangeMt, scales: scales, dwRad: dw) ?? latestOutputs;
      }
    }
    received += s.length;
    _rxInWindow += s.length;
    _dirty = true;
  }

  void _onRemote(Uint8List p) {
    final List<RemoteSample> list;
    try {
      list = HubPacket.decode(p);
    } on PaddleFormatException {
      remoteBadPackets++;
      return;
    }
    final want = _remoteReadings.hasListener;
    for (final x in list) {
      final node = remotes.putIfAbsent(x.slot, () => RemoteNode(x.slot));
      final tUs = node.add(x);
      if (want) {
        final ps = PaddleSample(x.seq, tUs & 0xFFFFFFFF, x.raw, x.flags);
        _remoteReadings.add(RemoteReading(x.slot, node.info?.name, PaddleReading.of(ps, tUs, node.scales, null)));
      }
    }
    _dirty = true;
  }

  bool _quiet = false;
  bool _polling = false;

  /// Reads the hub's list of boards (`remote`): names, rates, ranges, battery,
  /// signal and loss per board.
  Future<void> refreshRemotes() async {
    if (!connected || _polling) return;
    _polling = true;
    try {
      _quiet = true;
      final lines = await console.ask(
        'remote',
        until: (l) => l.startsWith('remote:'),
        timeout: const Duration(seconds: 3),
      );
      for (final l in lines) {
        final i = RemoteNodeInfo.parse(l);
        if (i == null) continue;
        remotes.putIfAbsent(i.slot, () => RemoteNode(i.slot)).info = i;
      }
      _dirty = true;
    } catch (_) {
      /* a missed poll is harmless */
    } finally {
      _quiet = false;
      _polling = false;
    }
  }

  int _ticks = 0;
  void _onTick() {
    _ticks++;
    if (connected && isHub && _ticks % (remotePeriod.inMilliseconds ~/ 100).clamp(1, 100000) == 0) {
      unawaited(refreshRemotes());
    }
    if (_rxClock.elapsedMilliseconds >= 1000) {
      final secs = _rxClock.elapsedMilliseconds / 1000;
      for (final r in remotes.values) {
        r.tickRate(secs);
      }
      rxRate = _rxInWindow * 1000 / _rxClock.elapsedMilliseconds;
      _rxInWindow = 0;
      _rxClock.reset();
      _dirty = true;
    }
    if (connected && _ticks % (statsPeriod.inMilliseconds ~/ 100).clamp(1, 1000) == 0) {
      unawaited(_pollStats());
    }
    // Repaint at most 10 times a second; the chart itself animates per frame.
    if (_dirty) {
      _dirty = false;
      notifyListeners();
    }
  }

  Future<void> _pollStats() async {
    if (!connected) return;
    try {
      stats = PaddleStats.decode(await transport.readStats());
      _dirty = true;
    } catch (_) {
      /* a missed stats read is harmless */
    }
  }

  Future<void> refreshConfig() => _guard(() async {
    _applyStatus(await console.statusLines());
  });

  /// Sends one console command and re-reads the configuration.
  Future<bool> command(String cmd) => _guard(() async {
    if (recording && !_safeWhileRecording(cmd)) {
      throw const PaddleCommandException('', '录制中不能改参数，先停止录制');
    }
    _log('→ $cmd');
    await console.ask(cmd);
    gaps.restart();
    _applyStatus(await console.statusLines());
  });

  /// While recording only these leave the data unchanged.
  static bool _safeWhileRecording(String cmd) {
    final verb = cmd.trim().split(RegExp(r'\s+')).first;
    return const {'help', 'status', 'led', 'rgb', 'bat', 'remote', 'link'}.contains(verb);
  }

  void _applyStatus(List<String> lines) {
    _applyConfig(PaddleConfig.parseStatus(lines));
    node = NodeStatus.parse(lines);
    power = PowerStatus.parse(lines);
    link = LinkStatus.parse(lines);
    final cs = CalSummary.parse(lines);
    if (cs == null || !cs.valid) {
      calibration = null;
      latestOutputs = null;
    }
    calSummary = cs;
  }

  /// Takes a new configuration. When the unit scales changed, samples already
  /// in the live view (and a Hall zero point in raw counts) would be read
  /// with the wrong factors, so they are dropped.
  void _applyConfig(PaddleConfig next) {
    final a = config.scales, b = next.scales;
    if (a.hallRangeMt != b.hallRangeMt || a.accFsG != b.accFsG || a.gyroFsDps != b.gyroFsDps) {
      live.clear();
      hallZero = null;
      _log('量程已变，清空了屏幕上的旧曲线');
    }
    config = next;
  }

  /// Raw console line from the console panel. Same recording lock as the
  /// parameter page; the configuration is re-read after any change.
  Future<void> rawCommand(String cmd) async {
    if (recording && !_safeWhileRecording(cmd)) {
      _log('! 录制中只能发 help / status / led，先停止录制');
      notifyListeners();
      return;
    }
    _log('→ $cmd');
    try {
      await console.ask(
        cmd,
        until: (l) => l == 'ok' || l.startsWith('stats ') || l.startsWith('reset (stats)'),
        timeout: const Duration(seconds: 3),
      );
      if (!_safeWhileRecording(cmd) && connected) {
        gaps.restart();
        _applyStatus(await console.statusLines());
      }
    } catch (e) {
      _log('! $e');
    }
    notifyListeners();
  }

  Future<bool> _guard(Future<void> Function() f) async {
    if (!connected) return false;
    busy = true;
    lastError = null;
    notifyListeners();
    try {
      await f();
      return true;
    } catch (e) {
      lastError = '$e';
      _log('! $e');
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------ paddle_node
  /// `cal show`: the reply runs to the active block's `b0` line, then (newer
  /// firmware) the shake lines and maybe an unsaved edit block; all lines
  /// arriving within [tail] after `b0` are kept.
  Future<PaddleCalibration?> _calShow({Duration tail = const Duration(milliseconds: 200)}) async {
    final got = <String>[];
    final sub = console.lines.listen(got.add);
    try {
      await console.ask('cal show', until: (l) => l.trim().startsWith('b0 '));
      await Future<void>.delayed(tail);
    } finally {
      unawaited(sub.cancel());
    }
    final c = PaddleCalibration.parseShow(got);
    return c != null && c.valid ? c : null;
  }

  /// Reads the active calibration's numbers with `cal show`.
  Future<bool> refreshCalibration() => _guard(() async {
    calibration = await _calShow();
  });

  /// Stores shake compensation terms (from [ShakeFit]) in the board's
  /// calibration, keeping its matrix and zero point, and saves it. Needs
  /// paddle_node firmware with `cal acck/dwk/aref`.
  Future<bool> writeShakeCompensation(List<double> ka, List<double> kw, List<double> aref) => _guard(() async {
    if (recording) throw const PaddleCommandException('cal', '录制中不能改校准，先停止录制');
    for (final cmd in PaddleCalibration.shakeCommands(ka, kw, aref)) {
      _log('→ $cmd');
      try {
        await console.ask(cmd);
      } on PaddleCommandException catch (e) {
        if (cmd.startsWith('cal acck') && e.reply.contains('try help')) {
          throw const PaddleCommandException('cal acck', '板子固件还不支持晃动补偿，需要更新节点固件');
        }
        rethrow;
      }
    }
    _applyStatus(await console.statusLines());
    calibration = await _calShow();
  });

  /// Re-zeros the calibration after (re)mounting: the board averages the Hall
  /// field for 2 s (keep the paddle still), stores it as B0 and the chip
  /// temperature as TREF. Needs a saved calibration and `hallaxes xyz`.
  Future<bool> calZero() => _guard(() async {
    if (recording) throw const PaddleCommandException('cal zero', '录制中不能取零点，先停止录制');
    _log('→ cal zero');
    final lines = await console.ask(
      'cal zero',
      until: (l) => l.startsWith('cal zero'),
      timeout: const Duration(seconds: 8),
    );
    final last = lines.last;
    if (!last.startsWith('cal zero saved')) throw PaddleCommandException('cal zero', last);
    _applyStatus(await console.statusLines());
    calibration = await _calShow();
  });

  /// Makes [cal] the board's saved, active calibration.
  Future<bool> writeCalibration(PaddleCalibration cal) => _guard(() async {
    if (recording) throw const PaddleCommandException('cal', '录制中不能改校准，先停止录制');
    for (final cmd in cal.toCommands()) {
      _log('→ $cmd');
      await console.ask(cmd);
    }
    _applyStatus(await console.statusLines());
    calibration = await _calShow();
  });

  /// RGB LED chain on D5 (paddle_node 0.4.1+): every LED to [c] (all off for
  /// 0 0 0). [count] limits it to the first LEDs (1..8).
  Future<bool> setRgb(RgbColor c, {int? count}) async {
    final ok = await command(c.isOff ? 'rgb off' : 'rgb ${c.r} ${c.g} ${c.b}${count == null ? '' : ' $count'}');
    if (ok) {
      rgb = c;
      notifyListeners();
    }
    return ok;
  }

  /// Whether the board has the RGB chain command (paddle_node 0.4.1+).
  bool get hasRgb => power != null;

  /// Deletes the board's calibration.
  Future<bool> clearCalibration() => command('cal clear');

  /// Stores the current parameters as the board's power-on defaults.
  Future<bool> saveSettings() => command('save');

  /// Forgets the saved parameters; the board goes back to its built-in defaults.
  Future<bool> restoreDefaults() => command('defaults');

  // ------------------------------------------------------------ parameters
  Future<bool> setRate(int hz) => command('rate $hz');
  Future<bool> setSpi(int khz) => command('spi $khz');
  Future<bool> setTiming(bool eco) => command('timing ${eco ? 'eco' : 'precise'}');
  Future<bool> setStream(bool on) => command('stream ${on ? 'on' : 'off'}');
  Future<bool> setAcq(bool on) => command('acq ${on ? 'on' : 'off'}');
  Future<bool> setSensor(String which, bool on) => command('$which ${on ? 'on' : 'off'}');
  Future<bool> setHallAvg(int n) => command('hallavg $n');
  Future<bool> setHallRange(int mt) => command('hallrange $mt');
  Future<bool> setHallAxes(String axes) => command('hallaxes $axes');
  Future<bool> setHallOs(int n) => command('hallos $n');
  Future<bool> setHallTempco(String tc) => command('halltc $tc');
  Future<bool> setXtemp(bool on) => command('xtemp ${on ? 'on' : 'off'}');
  Future<bool> setAccFs(int g) => command('accfs $g');
  Future<bool> setGyroFs(int dps) => command('gyrofs $dps');
  Future<bool> setImuOdr(int hz) => command('odr $hz');
  Future<bool> setTx(int dbm) => command('tx $dbm');
  Future<bool> setLed(String color) => command('led $color');
  Future<bool> resetStats() => command('reset');

  /// Takes the mean of the last [seconds] of Hall data as the zero point.
  bool zeroHall({double seconds = 0.5}) {
    if (live.length == 0) return false;
    final from = live.lowerBound(live.latestT - seconds);
    // Per axis: with paddle_bench 0.3 any subset of the axes may be converted.
    final sum = [0.0, 0.0, 0.0];
    final n = [0, 0, 0];
    for (var i = from; i < live.length; i++) {
      for (var c = 0; c < 3; c++) {
        if (!live.has(i, c)) continue;
        sum[c] += live.raw(i, c);
        n[c]++;
      }
    }
    if (n.every((k) => k == 0)) return false;
    hallZero = [for (var c = 0; c < 3; c++) n[c] == 0 ? 0.0 : sum[c] / n[c]];
    notifyListeners();
    return true;
  }

  void clearHallZero() {
    hallZero = null;
    notifyListeners();
  }

  // ------------------------------------------------------------ recording
  bool get recording => recorder != null;

  Future<void> startRecording(Directory dir, String name) async {
    if (recorder != null) return;
    final now = DateTime.now();
    final stamp =
        '${now.year}${_pad2(now.month)}${_pad2(now.day)}-${_pad2(now.hour)}${_pad2(now.minute)}${_pad2(now.second)}';
    final file = File('${dir.path}/$stamp${Pbr.ext}');
    recorder = await RecordingWriter.create(
      file,
      RecordingHeader(
        startedAt: now,
        device: deviceName,
        name: name.isEmpty ? stamp : name,
        config: config,
        calibration: calibration,
      ),
    );
    notifyListeners();
  }

  Future<File?> stopRecording() async {
    final r = recorder;
    if (r == null) return null;
    recorder = null;
    await r.close();
    notifyListeners();
    return r.file;
  }

  void _stopRecordingQuietly() {
    final r = recorder;
    recorder = null;
    unawaited(r?.close());
  }

  static String _pad2(int v) => v.toString().padLeft(2, '0');

  Future<void> disconnect() async {
    await stopRecording();
    await transport.close();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _dataSub?.cancel();
    _lineSub?.cancel();
    _stopRecordingQuietly();
    unawaited(_samples.close());
    unawaited(_readings.close());
    unawaited(_remoteReadings.close());
    _remoteSub?.cancel();
    unawaited(console.close());
    super.dispose();
  }
}
