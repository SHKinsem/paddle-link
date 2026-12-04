import 'dart:typed_data';

/// One decoded sample, raw sensor counts. Channels that were switched off on
/// the board are flagged, never zero-filled: check [hallOn]/[imuOn]/[magOn].
final class PaddleSample {
  /// Per-sample counter from the board (u16, wraps).
  final int seq;

  /// Board timestamp in microseconds (u32, wraps after ~71 min).
  final int tUs;

  /// hall x,y,z, acc x,y,z, gyro x,y,z, mag x,y,z (int16 counts).
  final Int16List raw;
  final int flags;

  /// TMAG5170 TEMP_RESULT code (paddle_bench 0.3 `xtemp on`); valid when
  /// flags bit 7 is set, see [tempC].
  final int tempRaw;
  const PaddleSample(this.seq, this.tUs, this.raw, this.flags, [this.tempRaw = 0]);

  bool get hasTemp => flags & 0x80 != 0;
  double? get tempC => hasTemp ? hallTempC(tempRaw) : null;

  /// TMAG5170 temperature: 25 °C + (code - 17522) / 60. The absolute value
  /// is only roughly calibrated; differences are what temperature
  /// compensation needs.
  static double hallTempC(int code) => 25 + (code - 17522) / 60.0;

  bool get hallCrcOk => flags & 1 != 0;
  bool get hallOn => flags & 2 != 0;
  bool get imuOn => flags & 4 != 0;
  bool get magOn => flags & 8 != 0;

  /// paddle_bench 0.3+: Hall channel [axis] (0..2) was not converted (value is 0).
  bool hallAxisOff(int axis) => flags & (0x10 << axis) != 0;

  /// Whether channel [c] (0..11) carries a measurement in this sample.
  bool has(int c) => PaddleSample.flagsHave(flags, c);

  static bool flagsHave(int flags, int c) => c < 3
      ? flags & 2 != 0 && flags & (0x10 << c) == 0
      : c < 9
      ? flags & 4 != 0
      : flags & 8 != 0;
}

final class PaddleFormatException implements Exception {
  final String message;
  const PaddleFormatException(this.message);
  @override
  String toString() => 'PaddleFormatException: $message';
}

/// DATA notification: [u16 seq0][u8 n][u8 format] + n samples.
/// format 0: 29-byte samples; format 1 (paddle_bench 0.3 `xtemp on`): the
/// same 29 bytes + i16 chip temperature code.
abstract final class PaddlePacket {
  static const header = 4, sampleBytes = 29, sampleBytesTemp = 31;

  /// Sample size for a packet's format byte (unknown formats: null).
  static int? sampleSize(int format) => format == 0
      ? sampleBytes
      : format == 1
      ? sampleBytesTemp
      : null;

  static List<PaddleSample> decode(Uint8List p) {
    if (p.length < header) throw const PaddleFormatException('short packet');
    final b = ByteData.sublistView(p);
    final seq0 = b.getUint16(0, Endian.little);
    final n = p[2];
    final sz = sampleSize(p[3]);
    if (sz == null) throw PaddleFormatException('unknown sample format ${p[3]}');
    if (p.length < header + n * sz) {
      throw PaddleFormatException('packet says $n samples but has ${p.length} bytes');
    }
    return List.generate(n, (i) {
      final o = header + i * sz;
      final raw = Int16List(12);
      for (var j = 0; j < 12; j++) {
        raw[j] = b.getInt16(o + 4 + 2 * j, Endian.little);
      }
      final temp = sz == sampleBytesTemp ? b.getInt16(o + 29, Endian.little) : 0;
      final flags = sz == sampleBytesTemp ? p[o + 28] : p[o + 28] & 0x7F;
      return PaddleSample((seq0 + i) & 0xFFFF, b.getUint32(o, Endian.little), raw, flags, temp);
    }, growable: false);
  }

  /// Builds a packet (tests and file round-trips).
  static Uint8List encode(List<PaddleSample> s, {bool withTemp = false}) {
    final sz = withTemp ? sampleBytesTemp : sampleBytes;
    final out = Uint8List(header + s.length * sz);
    final b = ByteData.sublistView(out);
    if (s.isNotEmpty) b.setUint16(0, s.first.seq & 0xFFFF, Endian.little);
    out[2] = s.length;
    out[3] = withTemp ? 1 : 0;
    for (var i = 0; i < s.length; i++) {
      final o = header + i * sz;
      if (withTemp) b.setInt16(o + 29, s[i].tempRaw, Endian.little);
      b.setUint32(o, s[i].tUs & 0xFFFFFFFF, Endian.little);
      for (var j = 0; j < 12; j++) {
        b.setInt16(o + 4 + 2 * j, s[i].raw[j], Endian.little);
      }
      out[o + 28] = s[i].flags;
    }
    return out;
  }
}

/// STATS characteristic (52 bytes, refreshed by the board once a second).
/// Counters reset whenever the rate, SPI clock or sensor power changes.
final class PaddleStats {
  final int frames, late, maxLateUs, maxAcqUs, avgAcqUs, ringDrops, notifyFail;
  final int hallCrcErr, notifies, sentSamples, uptimeMs;
  final int rateHz, spiKhz, mtu, intervalUnits;
  const PaddleStats({
    required this.frames,
    required this.late,
    required this.maxLateUs,
    required this.maxAcqUs,
    required this.avgAcqUs,
    required this.ringDrops,
    required this.notifyFail,
    required this.hallCrcErr,
    required this.notifies,
    required this.sentSamples,
    required this.uptimeMs,
    required this.rateHz,
    required this.spiKhz,
    required this.mtu,
    required this.intervalUnits,
  });

  double get intervalMs => intervalUnits * 1.25;

  static PaddleStats decode(Uint8List p) {
    if (p.length < 52) throw PaddleFormatException('stats has ${p.length} bytes, want 52');
    final b = ByteData.sublistView(p);
    int u32(int i) => b.getUint32(4 * i, Endian.little);
    int u16(int o) => b.getUint16(o, Endian.little);
    return PaddleStats(
      frames: u32(0),
      late: u32(1),
      maxLateUs: u32(2),
      maxAcqUs: u32(3),
      avgAcqUs: u32(4),
      ringDrops: u32(5),
      notifyFail: u32(6),
      hallCrcErr: u32(7),
      notifies: u32(8),
      sentSamples: u32(9),
      uptimeMs: u32(10),
      rateHz: u16(44),
      spiKhz: u16(46),
      mtu: u16(48),
      intervalUnits: u16(50),
    );
  }
}

/// Turns the u32 microsecond timestamps into a monotonic count that survives
/// the 71-minute wrap.
final class TimeUnwrapper {
  int? _last;
  int _base = 0;
  int unwrap(int tUs) {
    final last = _last;
    if (last != null && tUs < last && last - tUs > 0x80000000) _base += 0x100000000;
    _last = tUs;
    return _base + tUs;
  }

  void reset() {
    _last = null;
    _base = 0;
  }
}
