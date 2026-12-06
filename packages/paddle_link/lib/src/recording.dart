import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'util.dart';
import 'config.dart';
import 'node.dart';
import 'protocol.dart';

/// Phone-side recording file (PBR1): the DATA notifications exactly as they
/// arrived, so nothing is lost or re-quantized.
///
///   "PBR1" | u32 header length | header JSON (utf-8)
///   then per notification: u32 phone ms since start | u16 length | payload
///
/// A file cut short (app killed) still reads up to the last whole record.
abstract final class Pbr {
  static const magic = [0x50, 0x42, 0x52, 0x31];
  static const ext = '.pbr';
}

final class RecordingHeader {
  final DateTime startedAt;
  final String device, name;
  final PaddleConfig config;

  /// paddle_node: the calibration active when recording started; the CSV
  /// then has its outputs as extra columns.
  final PaddleCalibration? calibration;
  const RecordingHeader({
    required this.startedAt,
    required this.device,
    required this.name,
    required this.config,
    this.calibration,
  });

  Map<String, Object> toJson() => {
    'format': 'PBR1',
    'started_at': startedAt.toUtc().toIso8601String(),
    'device': device,
    'name': name,
    'config': config.toJson(),
    if (calibration != null) 'calibration': calibration!.toJson(),
  };

  static RecordingHeader fromJson(Map<String, Object?> j) => RecordingHeader(
    startedAt: DateTime.tryParse(j['started_at'] as String? ?? '')?.toLocal() ?? DateTime(1970),
    device: j['device'] as String? ?? '',
    name: j['name'] as String? ?? '',
    config: PaddleConfig.fromJson((j['config'] as Map?)?.cast<String, Object?>() ?? const {}),
    calibration: j['calibration'] is Map
        ? PaddleCalibration.fromJson((j['calibration'] as Map).cast<String, Object?>())
        : null,
  );
}

/// Where a recording's bytes go: a file on phones ([RecordingWriter.create]),
/// browser storage on the web (paddle_link_debug's web store).
abstract interface class RecordingOutput {
  void add(List<int> bytes);
  Future<void> close();
}

final class _FileOutput implements RecordingOutput {
  final IOSink _sink;
  _FileOutput(this._sink);
  @override
  void add(List<int> bytes) => _sink.add(bytes);
  @override
  Future<void> close() async {
    await _sink.flush();
    await _sink.close();
  }
}

/// Appends notifications to a PBR1 recording. Not thread-safe; one writer.
final class RecordingWriter {
  /// The file written to; null when recording to another [RecordingOutput].
  final File? file;

  /// File name of the recording (`<stamp>.pbr`).
  final String fileName;
  final RecordingHeader header;
  final RecordingOutput _out;
  final Stopwatch _clock = Stopwatch();
  int samples = 0, packets = 0, bytes = 0;
  bool _closed = false;

  RecordingWriter._(this.file, this.fileName, this.header, this._out);

  static Future<RecordingWriter> create(File file, RecordingHeader header) async {
    await file.parent.create(recursive: true);
    return open(_FileOutput(file.openWrite()), header, fileName: file.uri.pathSegments.last, file: file);
  }

  /// Starts a recording on any [out] (writes the PBR1 header right away).
  static RecordingWriter open(RecordingOutput out, RecordingHeader header, {required String fileName, File? file}) {
    final h = utf8.encode(jsonEncode(header.toJson()));
    final len = ByteData(4)..setUint32(0, h.length, Endian.little);
    out.add(Pbr.magic);
    out.add(len.buffer.asUint8List());
    out.add(h);
    final w = RecordingWriter._(file, fileName, header, out);
    w.bytes = 8 + h.length;
    w._clock.start();
    return w;
  }

  /// The PBR1 file header alone (for re-writing a header, e.g. on rename).
  static Uint8List headerBytes(RecordingHeader header) {
    final h = utf8.encode(jsonEncode(header.toJson()));
    final out = Uint8List(8 + h.length);
    out.setAll(0, Pbr.magic);
    ByteData.sublistView(out).setUint32(4, h.length, Endian.little);
    out.setAll(8, h);
    return out;
  }

  Duration get elapsed => _clock.elapsed;

  void add(Uint8List packet) {
    if (_closed || packet.length < PaddlePacket.header) return;
    final rec = ByteData(6)
      ..setUint32(0, _clock.elapsedMilliseconds, Endian.little)
      ..setUint16(4, packet.length, Endian.little);
    _out.add(rec.buffer.asUint8List());
    _out.add(packet);
    packets++;
    samples += packet[2];
    bytes += 6 + packet.length;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _clock.stop();
    await _out.close();
  }
}

/// A whole recording decoded into column arrays.
final class RecordingData {
  final RecordingHeader header;

  /// Seconds since the first sample (board clock, wrap-corrected).
  final Float64List t;
  final Uint16List seq;

  /// Raw counts, channel-major: raw[c * length + i].
  final Int16List raw;
  final Uint8List flags;

  /// Chip temperature codes (valid where flags bit 7 is set).
  final Int16List temp;

  /// Samples the board numbered but the phone never got (BLE losses).
  final int missing;

  /// Times the board restarted its counter (a parameter changed).
  final int restarts;
  final bool truncated;

  RecordingData(
    this.header,
    this.t,
    this.seq,
    this.raw,
    this.flags,
    this.temp,
    this.missing,
    this.restarts,
    this.truncated,
  );

  bool hasTemp(int i) => flags[i] & 0x80 != 0;
  double? tempC(int i) => hasTemp(i) ? PaddleSample.hallTempC(temp[i]) : null;

  int get length => t.length;
  Duration get duration => Duration(microseconds: length == 0 ? 0 : (t.last * 1e6).round());
  int rawAt(int channel, int i) => raw[channel * length + i];
  double value(int channel, int i) => rawAt(channel, i) * header.config.scales.factor(channel);
  bool has(int channel, int i) => PaddleSample.flagsHave(flags[i], channel);

  static RecordingHeader readHeader(Uint8List bytes) {
    if (bytes.length < 8 || !_isPbr(bytes)) throw const PaddleFormatException('不是 PBR1 录制文件');
    final hl = ByteData.sublistView(bytes).getUint32(4, Endian.little);
    if (8 + hl > bytes.length) throw const PaddleFormatException('文件头不完整');
    return RecordingHeader.fromJson((jsonDecode(utf8.decode(bytes.sublist(8, 8 + hl))) as Map).cast());
  }

  static bool _isPbr(Uint8List b) => b[0] == 0x50 && b[1] == 0x42 && b[2] == 0x52 && b[3] == 0x31;

  static RecordingData decode(Uint8List bytes) {
    final header = readHeader(bytes);
    final bd = ByteData.sublistView(bytes);
    final first = 8 + bd.getUint32(4, Endian.little);
    // Pass 1: find the whole, well-formed packets and count their samples, so
    // pass 2 can fill flat arrays without a per-sample object (long recordings
    // at 1 kHz have millions of samples).
    final offsets = <int>[];
    var n = 0, o = first;
    var truncated = false;
    while (o < bytes.length) {
      if (o + 6 > bytes.length) {
        truncated = true;
        break;
      }
      final len = bd.getUint16(o + 4, Endian.little);
      if (o + 6 + len > bytes.length) {
        truncated = true;
        break;
      }
      final cnt = len >= PaddlePacket.header ? bytes[o + 6 + 2] : -1;
      final sz = len >= PaddlePacket.header ? PaddlePacket.sampleSize(bytes[o + 6 + 3]) : null;
      if (cnt < 0 || sz == null || len < PaddlePacket.header + cnt * sz) {
        truncated = true; // malformed record: skip it
      } else {
        offsets.add(o + 6);
        n += cnt;
      }
      o += 6 + len;
    }
    final t = Float64List(n), seq = Uint16List(n), raw = Int16List(n * 12), flags = Uint8List(n), temp = Int16List(n);
    final unwrap = TimeUnwrapper();
    final gaps = WrappingSequenceTracker();
    int? t0;
    var i = 0;
    for (final p in offsets) {
      final seq0 = bd.getUint16(p, Endian.little);
      final cnt = bytes[p + 2];
      final sz = PaddlePacket.sampleSize(bytes[p + 3])!;
      for (var k = 0; k < cnt; k++, i++) {
        final so = p + PaddlePacket.header + k * sz;
        final sq = (seq0 + k) & 0xFFFF;
        gaps.accept(sq);
        final us = unwrap.unwrap(bd.getUint32(so, Endian.little));
        t0 ??= us;
        t[i] = (us - t0) / 1e6;
        seq[i] = sq;
        flags[i] = sz == PaddlePacket.sampleBytesTemp ? bytes[so + 28] : bytes[so + 28] & 0x7F;
        if (sz == PaddlePacket.sampleBytesTemp) temp[i] = bd.getInt16(so + 29, Endian.little);
        for (var c = 0; c < 12; c++) {
          raw[c * n + i] = bd.getInt16(so + 4 + 2 * c, Endian.little);
        }
      }
    }
    return RecordingData(header, t, seq, raw, flags, temp, gaps.missing, gaps.restarts, truncated);
  }

  /// CSV in physical units. Channels that were off are left empty.
  void writeCsv(StringSink out) {
    final c = header.config;
    out.writeln(
      '# paddle recording "${header.name}" device ${header.device} '
      'started ${header.startedAt.toIso8601String()}',
    );
    out.writeln(
      '# rate ${c.rateHz} Hz, hall avg ${c.hallAvg}x range ±${c.hallRangeMt} mT, '
      'acc ±${c.accFsG} g, gyro ±${c.gyroFsDps} dps, imu odr ${c.imuOdrHz} Hz, ${c.firmware}',
    );
    out.writeln(
      '# samples $length, missing $missing, counter restarts $restarts${truncated ? ', file truncated' : ''}',
    );
    final cal = header.calibration;
    final outCols = cal == null
        ? const <String>[]
        : [for (final n in cal.outputNames) cal.unit.isEmpty ? n : '${n}_${cal.unit}'];
    if (cal != null) {
      out.writeln(
        '# calibration id ${cal.id}: out = M (B - B0 - TC (T - TREF)), outputs ${cal.outputNames.join(' ')}'
        '${cal.unit.isEmpty ? '' : ' in ${cal.unit}'}',
      );
    }
    out.writeln(['t_s', 'seq', ...Channels.csvNames, 'hall_crc_ok', 'hall_temp_C', ...outCols].join(','));
    final s = c.scales;
    final hallUt = s.hall * 1000;
    final k = List.generate(12, s.factor);
    final row = StringBuffer();
    for (var i = 0; i < length; i++) {
      row.clear();
      row.write(t[i].toStringAsFixed(6));
      row.write(',');
      row.write(seq[i]);
      for (var ch = 0; ch < 12; ch++) {
        row.write(',');
        if (has(ch, i)) row.write(_fmt(raw[ch * length + i] * k[ch], ch));
      }
      row.write(',');
      if (flags[i] & 2 != 0) row.write(flags[i] & 1);
      row.write(',');
      if (hasTemp(i)) row.write(PaddleSample.hallTempC(temp[i]).toStringAsFixed(2));
      if (cal != null) {
        final o = has(0, i) && has(1, i) && has(2, i)
            ? cal.apply([for (var ch = 0; ch < 3; ch++) raw[ch * length + i] * hallUt], tempC(i))
            : null;
        for (var k = 0; k < outCols.length; k++) {
          row.write(',');
          if (o != null) row.write(o[k].toStringAsPrecision(6));
        }
      }
      out.writeln(row);
    }
  }

  static String _fmt(double v, int ch) => v.toStringAsFixed(
    ch < 3
        ? 4
        : ch < 6
        ? 5
        : ch < 9
        ? 3
        : 2,
  );
}
