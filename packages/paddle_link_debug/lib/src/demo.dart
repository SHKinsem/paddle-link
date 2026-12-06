import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:paddle_link/paddle_link.dart';

/// A pretend paddle_node 0.6.2 hub, for trying the screens without a board:
/// answers the console like the firmware (status, cal show, remote, the
/// parameter commands), streams a ~1 Hz paddle stroke at the set rate, and
/// forwards two pretend nodes as 0.6.2 compressed blocks (6e5a0005).
final class PaddleDemoTransport implements PaddleHubTransport {
  static const name = 'PADDLE-NODE-DEMO';
  final _console = StreamController<Uint8List>.broadcast();
  final _data = StreamController<Uint8List>.broadcast();
  final _remote = StreamController<Uint8List>.broadcast();
  final _gone = Completer<void>();
  final _rnd = math.Random(1);
  final _clock = Stopwatch()..start();
  Timer? _timer;
  int rate = 100, hallRange = 150, hallAvg = 32, accFs = 16, gyroFs = 2000, odr = 208, tx = 0;
  String axes = 'xyz', tc = 'off', led = 'off';
  bool xtemp = true, acq = true, stream = true, hall = true, imu = true, mag = true;
  int _seq = 0, _frames = 0, _sent = 0;
  double _due = 0;
  int _lastUs = 0;
  final _nodeSeq = [0, 0];

  PaddleDemoTransport() {
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) => _tick());
  }

  // ------------------------------------------------------------ console
  List<String> get _status => [
    'cfg rate $rate Hz, spi 1000 kHz, timing precise, acq ${_oo(acq)}, stream ${_oo(stream)}, tx $tx dBm',
    'pwr hall ${_oo(hall)}, imu ${_oo(imu)}, mag ${_oo(mag)}, nor on (last apply ok), usb yes',
    'ble connected, mtu 247, interval 12 x1.25 ms',
    'rng hall avg ${hallAvg}x range $hallRange mT, acc $accFs g, gyro $gyroFs dps, odr $odr Hz, fw paddle_node 0.6.2 (演示)',
    'hal2 axes $axes, os 1x, os_eff 1x, tc $tc, xtemp ${_oo(xtemp)}',
    'node $name, boots 7, saved yes, health ok (imu ok, hall ok), checks 120, bad 0, reinit 0, temp 24.6 C, '
        'imu lsm6dso32 (detected)',
    'cal id 20261206, outputs bendA - twist, unit kg, tref 24.00 C',
    'bat 3.952 V ~74 %, charging no, usb yes, ntc cell 24.1 C, ntc mag not fitted',
    'link hub, slots 4, frames ${_frames ~/ 2}, rx ${_frames ~/ 2}, crcErr 0, nodes 2, fwd off, adv slow (auto)',
    'stats frames $_frames, late 0, maxLate 3 us, acq avg 120 max 140 us, ringDrop 0, notifyFail 0, hallCrc 0, '
        'sent $_sent, uptime ${_clock.elapsed.inSeconds} s',
  ];

  static const _calShow = [
    'active: valid, id 20261206, unit kg',
    '  m 0 bendA: 0.002 0 0.0004',
    '  m 1 -: 0 0 0',
    '  m 2 twist: 0 0.001 0',
    '  b0 120.00 -80.00 5000.00 uT, tc 0 0 0 uT/C, tref 24.00 C',
  ];

  static String _oo(bool b) => b ? 'on' : 'off';

  void _say(List<String> lines) => Timer(
    const Duration(milliseconds: 20),
    () => _console.isClosed ? null : _console.add(Uint8List.fromList(utf8.encode('${lines.join('\r\n')}\r\n'))),
  );

  List<String> get _remoteLines => [
    for (var i = 0; i < 2; i++)
      'rxinfo $i PADDLE-NODE-${i == 0 ? 'A101' : 'B202'} rate 100 hall 150 acc 16 gyro 2000 bat ${3900 - 60 * i} '
          'temp ${(23.5 + i).toStringAsFixed(1)} status 0x${(i == 0 ? 0x03 : 0x01).toRadixString(16).padLeft(2, '0')} '
          'rssi ${-58 - 9 * i} pkts ${_nodeSeq[i] ~/ 10} samples ${_nodeSeq[i]} lost 0 dup 0 ooo 0 resync 0 overflow 0 age 20',
    'remote: 2 node(s) heard',
  ];

  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = utf8.decode(bytes, allowMalformed: true).trim();
    final p = cmd.split(RegExp(r'\s+'));
    int? n(int i) => p.length > i ? int.tryParse(p[i]) : null;
    bool on(int i) => p.length > i && p[i] == 'on';
    switch (p.first) {
      case 'status':
        return _say(_status);
      case 'cal' when p.length > 1 && p[1] == 'show':
        return _say(_calShow);
      case 'cal' when p.length > 1 && p[1] == 'zero':
        _say(['zeroing: keep the paddle still for 2 s']);
        Timer(
          const Duration(seconds: 2),
          () => _say(['cal zero saved: b0 120.00 -80.00 5000.00 uT, tref 24.00 C (200 samples)']),
        );
        return;
      case 'remote':
        return _say(_remoteLines);
      case 'help':
        return _say([
          '演示板子：status | rate <Hz> | hallrange <mT> | hallavg <n> | hallaxes <xyz> | accfs | gyrofs | odr | led <颜色> | '
              'rgb r g b | xtemp on|off | hall/imu/mag on|off | acq on|off | stream on|off | remote | cal show | cal zero',
          'ok',
        ]);
      case 'rate':
        rate = (n(1) ?? rate).clamp(10, 1000);
      case 'hallrange':
        hallRange = n(1) ?? hallRange;
      case 'hallavg':
        hallAvg = n(1) ?? hallAvg;
      case 'hallaxes':
        axes = p.length > 1 ? p[1] : axes;
      case 'halltc':
        tc = p.length > 1 ? p[1] : tc;
      case 'accfs':
        accFs = n(1) ?? accFs;
      case 'gyrofs':
        gyroFs = n(1) ?? gyroFs;
      case 'odr':
        odr = n(1) ?? odr;
      case 'tx':
        tx = n(1) ?? tx;
      case 'led':
        led = p.length > 1 ? p[1] : led;
      case 'xtemp':
        xtemp = on(1);
      case 'hall':
        hall = on(1);
      case 'imu':
        imu = on(1);
      case 'mag':
        mag = on(1);
      case 'acq':
        acq = on(1);
      case 'stream':
        stream = on(1);
      case 'bat':
        return _say(['bat 3.952 V ~74 %, charging no, usb yes, ntc cell 24.1 C, ntc mag not fitted', 'ok']);
      case 'reset':
        _frames = 0;
        _sent = 0;
        return _say(['reset (stats)']);
      default:
        break;
    }
    _say(['ok']);
  }

  // ------------------------------------------------------------ data
  Int16List _sample(double t, {double phase = 0, double amp = 1}) {
    final stroke = math.sin(2 * math.pi * (t + phase)); // ~60 strokes a minute
    final pull = math.max(0.0, stroke);
    double noise(double s) => (_rnd.nextDouble() - 0.5) * 2 * s;
    final hallK = 32768 / hallRange; // counts per mT
    final r = Int16List(12);
    final v = [
      (0.12 + 0.35 * pull * amp + noise(0.01)) * hallK,
      (-0.08 + 0.10 * stroke * amp + noise(0.01)) * hallK,
      (5.0 + 1.5 * pull * pull * amp + noise(0.015)) * hallK,
      (0.1 * stroke + noise(0.01)) / (accFs / 32768),
      (0.3 * math.cos(2 * math.pi * (t + phase)) + noise(0.01)) / (accFs / 32768),
      (1.0 + 0.4 * pull + noise(0.01)) / (accFs / 32768),
      (40 * stroke + noise(1)) / (gyroFs / 32768),
      (15 * math.cos(2 * math.pi * (t + phase)) + noise(1)) / (gyroFs / 32768),
      (5 * stroke + noise(1)) / (gyroFs / 32768),
      (22 + noise(0.3)) / Scales.mag,
      (-5 + 3 * stroke + noise(0.3)) / Scales.mag,
      (40 + noise(0.3)) / Scales.mag,
    ];
    for (var c = 0; c < 12; c++) {
      r[c] = v[c].round().clamp(-32768, 32767);
    }
    return r;
  }

  int get _flags {
    var f = 0;
    if (hall) f |= 3;
    for (var a = 0; a < 3; a++) {
      if (!axes.contains('xyz'[a])) f |= 0x10 << a;
    }
    if (imu) f |= 4;
    if (mag) f |= 8;
    return f;
  }

  void _tick() {
    if (_gone.isCompleted) return;
    // Own samples (DATA characteristic, paddle_bench format).
    if (acq) {
      _due += rate * 0.05;
      final batch = <PaddleSample>[];
      while (_due >= 1) {
        _due -= 1;
        _lastUs += (1e6 / rate).round();
        final f = _flags | (xtemp ? 0x80 : 0);
        batch.add(PaddleSample(_seq, _lastUs & 0xFFFFFFFF, _sample(_lastUs / 1e6), f, 17522 + 60 + _rnd.nextInt(5)));
        _seq = (_seq + 1) & 0xFFFF;
        _frames++;
      }
      if (stream) {
        for (var i = 0; i < batch.length; i += 7) {
          final part = batch.sublist(i, math.min(i + 7, batch.length));
          _data.add(PaddlePacket.encode(part, withTemp: xtemp));
          _sent += part.length;
        }
      }
    }
    // Two pretend nodes through the hub, 100 Hz each, a block every 100 ms.
    if (_clock.elapsedMilliseconds ~/ 50 % 2 == 0) {
      for (var slot = 0; slot < 2; slot++) {
        final seq0 = _nodeSeq[slot];
        final s = [
          for (var k = 0; k < 10; k++) (_sample((seq0 + k) / 100, phase: 0.15 * slot, amp: 1 - 0.3 * slot), 0x0F),
        ];
        _remote.add(encodeRemoteBlock(slot, seq0 & 0xFFFF, s));
        _nodeSeq[slot] += 10;
      }
    }
  }

  /// 0.6.2 hub notification `[0xB2][slot][seq0][n]` + key block ([PackCodec],
  /// the same coder as the firmware's node_pack.h).
  static Uint8List encodeRemoteBlock(int slot, int seq0, List<(Int16List, int)> s) {
    final n = s.length;
    final vals = Int16List(n * 12), flags = Uint8List(n);
    for (var i = 0; i < n; i++) {
      vals.setRange(i * 12, i * 12 + 12, s[i].$1);
      flags[i] = s[i].$2;
    }
    return Uint8List.fromList([0xB2, slot, seq0 & 0xFF, seq0 >> 8 & 0xFF, n, ...PackCodec.encode(vals, flags, n)]);
  }

  @override
  Stream<Uint8List> get console => _console.stream;
  @override
  Stream<Uint8List> get data => _data.stream;
  @override
  Stream<Uint8List> get remote => _remote.stream;
  @override
  Future<void> get disconnected => _gone.future;

  @override
  Future<Uint8List> readStats() async {
    final b = ByteData(52);
    final vals = [_frames, 0, 3, 140, 120, 0, 0, 0, _sent ~/ 7, _sent, _clock.elapsedMilliseconds];
    for (var i = 0; i < 11; i++) {
      b.setUint32(4 * i, vals[i] & 0xFFFFFFFF, Endian.little);
    }
    b.setUint16(44, rate, Endian.little);
    b.setUint16(46, 1000, Endian.little);
    b.setUint16(48, 247, Endian.little);
    b.setUint16(50, 12, Endian.little);
    return b.buffer.asUint8List();
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    if (!_gone.isCompleted) _gone.complete();
  }
}
