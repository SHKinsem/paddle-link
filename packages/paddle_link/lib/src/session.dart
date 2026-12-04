import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:link_core/link_core.dart';
import 'config.dart';
import 'console.dart';
import 'live.dart';
import 'protocol.dart';
import 'recording.dart';
import 'transport.dart';

/// One connected board: live data, parameters, phone-side recording.
/// Pure state + logic; widgets only render it.
final class PaddleSession extends ChangeNotifier {
  final PaddleTransport transport;
  final String deviceName;
  final PaddleConsole console;
  final LiveBuffer live = LiveBuffer(60000);
  final WrappingSequenceTracker gaps = WrappingSequenceTracker();
  final Duration statsPeriod;

  PaddleConfig config = const PaddleConfig();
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

  StreamSubscription<Uint8List>? _dataSub;
  StreamSubscription<String>? _lineSub;
  Timer? _tick;
  int _rxInWindow = 0;
  final Stopwatch _rxClock = Stopwatch()..start();
  bool _dirty = false;

  PaddleSession(this.transport, {required this.deviceName, this.statsPeriod = const Duration(seconds: 1)})
    : console = PaddleConsole(transport) {
    _dataSub = transport.data.listen(_onData);
    _lineSub = console.lines.listen((l) => _log('← $l'));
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
    for (final x in s) {
      gaps.accept(x.seq);
      live.add(x);
    }
    received += s.length;
    _rxInWindow += s.length;
    _dirty = true;
  }

  int _ticks = 0;
  void _onTick() {
    _ticks++;
    if (_rxClock.elapsedMilliseconds >= 1000) {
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
    _applyConfig(await console.status());
  });

  /// Sends one console command and re-reads the configuration.
  Future<bool> command(String cmd) => _guard(() async {
    if (recording && !_safeWhileRecording(cmd)) {
      throw const PaddleCommandException('', '录制中不能改参数，先停止录制');
    }
    _log('→ $cmd');
    await console.ask(cmd);
    gaps.restart();
    _applyConfig(await console.status());
  });

  /// While recording only these leave the data unchanged.
  static bool _safeWhileRecording(String cmd) {
    final verb = cmd.trim().split(RegExp(r'\s+')).first;
    return const {'help', 'status', 'led'}.contains(verb);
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
        _applyConfig(await console.status());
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
    final stamp = '${now.year}${_2(now.month)}${_2(now.day)}-${_2(now.hour)}${_2(now.minute)}${_2(now.second)}';
    final file = File('${dir.path}/$stamp${Pbr.ext}');
    recorder = await RecordingWriter.create(
      file,
      RecordingHeader(startedAt: now, device: deviceName, name: name.isEmpty ? stamp : name, config: config),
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

  static String _2(int v) => v.toString().padLeft(2, '0');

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
    unawaited(console.close());
    super.dispose();
  }
}
