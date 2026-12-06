import 'dart:typed_data';
import 'config.dart';
import 'live.dart';
import 'reading.dart';
import 'util.dart';
import 'protocol.dart';

/// A sample another board sent to the connected hub over the board-to-board
/// link (paddle_node 0.5+ `role hub`), forwarded on [PaddleGattHub.remote].
/// No board timestamp: samples are numbered by the link sequence ([seq],
/// u16) at the node's rate.
final class RemoteSample {
  final int slot, seq;

  /// Raw codes in the same order as [PaddleSample.raw].
  final Int16List raw;
  final int flags;
  const RemoteSample(this.slot, this.seq, this.raw, this.flags);

  /// Whether channel [c] (0..11) carries a measurement (same flag bits as the
  /// direct stream).
  bool has(int c) => PaddleSample.flagsHave(flags, c);
}

/// The hub's forwarding characteristic (notify).
abstract final class PaddleGattHub {
  static const remote = '6e5a0005-b5a3-f393-e0a9-e50e24dcca9e';
}

/// Notifications on [PaddleGattHub.remote]:
///
/// * paddle_node 0.6.2+: `[0xB2][u8 slot][u16 seq0][u8 n]` + one compressed,
///   self-contained block of n consecutive samples of one node ([PackCodec]).
/// * paddle_node 0.5.x: `[u8 count]` + count × (`[u8 slot][u16 seq]` + 12 × i16
///   + u8 flags), uncompressed.
abstract final class HubPacket {
  static const block = 0xB2, legacyBytes = 28;

  static List<RemoteSample> decode(Uint8List p) {
    if (p.isEmpty) throw const PaddleFormatException('empty hub packet');
    if (p[0] == block) {
      if (p.length < 5) throw const PaddleFormatException('short hub block');
      final slot = p[1], seq0 = p[2] | (p[3] << 8), n = p[4];
      final vals = Int16List(n * 12);
      final flags = Uint8List(n);
      PackCodec.decode(Uint8List.sublistView(p, 5), n, vals, flags);
      return List.generate(
        n,
        (i) => RemoteSample(slot, (seq0 + i) & 0xFFFF, Int16List.sublistView(vals, i * 12, i * 12 + 12), flags[i]),
        growable: false,
      );
    }
    final n = p[0];
    if (p.length < 1 + n * legacyBytes) {
      throw PaddleFormatException('hub packet says $n samples but has ${p.length} bytes');
    }
    final b = ByteData.sublistView(p);
    return List.generate(n, (i) {
      final o = 1 + i * legacyBytes;
      final raw = Int16List(12);
      for (var j = 0; j < 12; j++) {
        raw[j] = b.getInt16(o + 3 + 2 * j, Endian.little);
      }
      return RemoteSample(p[o], b.getUint16(o + 1, Endian.little), raw, p[o + 27]);
    }, growable: false);
  }
}

/// Lossless delta + bit-packing of sample blocks (firmware node_pack.h,
/// reference pc/paddle_pack.py). Bits are read LSB first.
///
/// Key block: sample 0 raw (12 × 16 bits + 8-bit flags). Then per channel:
/// 1 bit order (0 = previous value, 1 = straight-line extrapolation once two
/// samples exist), 5 bits width w (≤ 16), and per following sample a w-bit
/// zigzag residual. Then per following sample 1 bit "flags unchanged", else
/// 8 bits of flags. Values wrap to int16.
abstract final class PackCodec {
  /// Decodes a key block of [n] samples from [data] into [vals] (sample-major,
  /// n × 12) and [flags]. Throws [PaddleFormatException] when [data] is short
  /// or malformed.
  static void decode(Uint8List data, int n, Int16List vals, Uint8List flags) {
    if (n == 0) return;
    if (vals.length < n * 12 || flags.length < n) throw ArgumentError('output too small');
    var pos = 0, acc = 0, have = 0;
    final len = data.length;
    int get(int bits) {
      while (have < bits) {
        if (pos >= len) throw const PaddleFormatException('compressed block truncated');
        acc |= data[pos++] << have;
        have += 8;
      }
      final v = acc & ((1 << bits) - 1);
      acc >>= bits;
      have -= bits;
      return v;
    }

    for (var c = 0; c < 12; c++) {
      vals[c] = get(16); // Int16List wraps to signed
    }
    flags[0] = get(8);
    for (var c = 0; c < 12; c++) {
      final order = get(1);
      final w = get(5);
      if (w > 16) throw const PaddleFormatException('bad width in compressed block');
      for (var i = 1; i < n; i++) {
        var res = 0;
        if (w != 0) {
          final z = get(w);
          res = (z >> 1) ^ -(z & 1);
        }
        final p1 = vals[(i - 1) * 12 + c];
        final pred = order == 1 && i >= 2 ? 2 * p1 - vals[(i - 2) * 12 + c] : p1;
        vals[i * 12 + c] = pred + res;
      }
    }
    for (var i = 1; i < n; i++) {
      flags[i] = get(1) == 1 ? flags[i - 1] : get(8);
    }
  }

  /// Reference encoder (tests and the decode benchmark): a key block of the
  /// [n] samples in [vals] (sample-major) and [flags].
  static Uint8List encode(Int16List vals, Uint8List flags, int n) {
    final out = BytesBuilder(copy: false);
    var acc = 0, have = 0;
    void put(int v, int bits) {
      acc |= (v & ((1 << bits) - 1)) << have;
      have += bits;
      while (have >= 8) {
        out.addByte(acc & 0xFF);
        acc >>= 8;
        have -= 8;
      }
    }

    int zz(int r) {
      r = (r & 0xFFFF);
      if (r & 0x8000 != 0) r -= 0x10000;
      return ((r << 1) ^ (r >> 15)) & 0xFFFF;
    }

    if (n == 0) return Uint8List(0);
    for (var c = 0; c < 12; c++) {
      put(vals[c], 16);
    }
    put(flags[0], 8);
    final r1 = List<int>.filled(n, 0), r2 = List<int>.filled(n, 0);
    for (var c = 0; c < 12; c++) {
      var m1 = 0, m2 = 0;
      for (var i = 1; i < n; i++) {
        final x = vals[i * 12 + c], p1 = vals[(i - 1) * 12 + c];
        r1[i] = zz(x - p1);
        r2[i] = i >= 2 ? zz(x - 2 * p1 + vals[(i - 2) * 12 + c]) : r1[i];
        if (r1[i] > m1) m1 = r1[i];
        if (r2[i] > m2) m2 = r2[i];
      }
      final w1 = m1.bitLength, w2 = m2.bitLength;
      final order = w2 < w1 ? 1 : 0;
      final w = order == 1 ? w2 : w1;
      put(order, 1);
      put(w, 5);
      for (var i = 1; i < n; i++) {
        put(order == 1 ? r2[i] : r1[i], w);
      }
    }
    for (var i = 1; i < n; i++) {
      if (flags[i] == flags[i - 1]) {
        put(1, 1);
      } else {
        put(0, 1);
        put(flags[i], 8);
      }
    }
    if (have > 0) out.addByte(acc & 0xFF);
    return out.takeBytes();
  }
}

/// One `rxinfo` line from the hub's `remote` command, e.g.
/// `rxinfo 0 PADDLE-NODE-1A2B rate 100 hall 150 acc 16 gyro 2000 bat 3920 temp 24.1 status 0x03
/// rssi -52 pkts 120 samples 1200 lost 0 dup 0 ooo 0 resync 0 overflow 0 age 20`.
final class RemoteNodeInfo {
  final int slot;
  final String name;
  final Map<String, String> fields;
  const RemoteNodeInfo(this.slot, this.name, this.fields);

  int? _i(String k) {
    final v = fields[k];
    if (v == null || v == '-') return null;
    return v.startsWith('0x') ? int.tryParse(v.substring(2), radix: 16) : int.tryParse(v);
  }

  int get rateHz => _i('rate') ?? 100;
  int? get batMv => _i('bat') == 0 ? null : _i('bat');
  double? get tempC => double.tryParse(fields['temp'] ?? '');
  int get status => _i('status') ?? 0;
  int? get rssi => _i('rssi');
  int get lost => _i('lost') ?? 0;
  int get samples => _i('samples') ?? 0;
  int get ageMs => _i('age') ?? 0;
  bool get healthOk => status & 1 != 0;
  bool get hasCal => status & 2 != 0;
  bool get usb => status & 4 != 0;
  bool get charging => status & 8 != 0;
  bool get noBattery => status & 16 != 0;
  bool get dso32 => status & 32 != 0;

  Scales get scales => Scales(hallRangeMt: _i('hall') ?? 150, accFsG: _i('acc') ?? 16, gyroFsDps: _i('gyro') ?? 2000);

  static RemoteNodeInfo? parse(String line) {
    final p = line.trim().split(RegExp(r'\s+'));
    if (p.length < 3 || p[0] != 'rxinfo') return null;
    final slot = int.tryParse(p[1]);
    if (slot == null) return null;
    final f = <String, String>{};
    for (var i = 3; i + 1 < p.length; i += 2) {
      f[p[i]] = p[i + 1];
    }
    return RemoteNodeInfo(slot, p[2], f);
  }
}

/// Decode speed of [PackCodec] on this device: [nodes] boards × [rateHz] for
/// [seconds] of synthetic paddle-like data, in 16-sample blocks.
final class PackBenchResult {
  final int samples;
  final Duration elapsed;
  final double bytesPerSample;
  const PackBenchResult(this.samples, this.elapsed, this.bytesPerSample);

  double get nsPerSample => elapsed.inMicroseconds * 1000 / samples;

  /// Share of one CPU core the live decode would use (samples arrive over
  /// [seconds] of real time).
  double cpuShare(double seconds) => elapsed.inMicroseconds / (seconds * 1e6);

  static PackBenchResult run({int nodes = 22, int rateHz = 100, double seconds = 10}) {
    const block = 16;
    final total = (nodes * rateHz * seconds).round();
    final blocks = <(Uint8List, int)>[];
    var t = 0;
    var bytes = 0;
    var seed = 12345;
    int rnd() => (seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF) % 9 - 4;
    while (t < total) {
      final n = total - t < block ? total - t : block;
      final vals = Int16List(n * 12);
      final flags = Uint8List(n);
      for (var i = 0; i < n; i++) {
        final k = (t + i) ~/ nodes;
        final ph = 2 * 3.141592653589793 * k / rateHz;
        for (var c = 0; c < 12; c++) {
          // ~1 Hz stroke on top of a static offset, plus a few counts of noise.
          final a = c < 3 ? 2000 : (c < 6 ? 4000 : (c < 9 ? 6000 : 300));
          vals[i * 12 + c] = (a * _sin(ph + c) + 500 * c).round() + rnd();
        }
        flags[i] = 0x8F;
      }
      final enc = PackCodec.encode(vals, flags, n);
      bytes += enc.length + 5;
      blocks.add((enc, n));
      t += n;
    }
    final vals = Int16List(block * 12);
    final flags = Uint8List(block);
    final sw = Stopwatch()..start();
    for (final (b, n) in blocks) {
      PackCodec.decode(b, n, vals, flags);
    }
    sw.stop();
    return PackBenchResult(total, sw.elapsed, bytes / total);
  }

  static double _sin(double x) {
    // Cheap sine, good enough for test data.
    x = x % (2 * 3.141592653589793);
    if (x > 3.141592653589793) x -= 2 * 3.141592653589793;
    return 1.27323954 * x - 0.405284735 * x * x.abs();
  }
}

/// What the phone knows about one board heard through the hub: its info from
/// `remote` and its recent samples.
final class RemoteNode {
  final int slot;
  RemoteNodeInfo? info;

  /// Recent samples for plotting (timestamps synthesized from the link
  /// sequence at the node's rate).
  final LiveBuffer live;
  final WrappingSequenceTracker gaps = WrappingSequenceTracker();
  int received = 0;

  /// Samples per second received (updated about once a second).
  double rxRate = 0;
  int _rxInWindow = 0;
  int? _lastSeq;
  int _tUs = 0;

  RemoteNode(this.slot, {int capacity = 12000}) : live = LiveBuffer(capacity);

  String get name => info?.name ?? 'slot $slot';
  int get rateHz => info?.rateHz ?? 100;
  Scales get scales => info?.scales ?? const Scales();

  /// Takes one sample; returns its time in µs on this node's synthesized clock.
  int add(RemoteSample s) {
    final last = _lastSeq;
    var step = 1;
    if (last != null) {
      final d = (s.seq - last) & 0xFFFF;
      // Forward gaps count as lost time; a jump back (node restarted its
      // counter) continues one sample period on.
      if (d != 0 && d < 0x8000) step = d;
    }
    _lastSeq = s.seq;
    if (last != null) _tUs += (step * 1e6 / rateHz).round();
    gaps.accept(s.seq);
    live.add(PaddleSample(s.seq, _tUs & 0xFFFFFFFF, s.raw, s.flags));
    received++;
    _rxInWindow++;
    return _tUs;
  }

  void tickRate(double seconds) {
    rxRate = _rxInWindow / seconds;
    _rxInWindow = 0;
  }
}

/// A forwarded sample in physical units, for apps.
final class RemoteReading {
  final int slot;

  /// Board name from the hub's `remote` list, when known yet.
  final String? name;
  final PaddleReading reading;
  const RemoteReading(this.slot, this.name, this.reading);
}
