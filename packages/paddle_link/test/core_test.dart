import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';

PaddleSample sample(int seq, int tUs, {int flags = 0x0F, int base = 0}) =>
    PaddleSample(seq, tUs, Int16List.fromList(List.generate(12, (c) => base + c * 100 - 600)), flags);

final class FakeTransport implements PaddleTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();
  final sent = <String>[];
  String Function(String cmd) reply = (c) => 'ok';
  Uint8List statsBytes = Uint8List(52);

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Future<void> get disconnected => gone.future;
  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    sent.add(cmd);
    scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList('${reply(cmd)}\r\n'.codeUnits)));
  }

  @override
  Future<Uint8List> readStats() async => statsBytes;
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}

const statusV2 = [
  'cfg rate 500 Hz, spi 4000 kHz, timing precise, acq on, stream on, tx 4 dBm',
  'pwr hall on, imu on, mag off, nor on (last apply ok), usb yes',
  'ble connected, mtu 247, interval 12 x1.25 ms',
  'rng hall avg 8x range 75 mT, acc 4 g, gyro 500 dps, odr 833 Hz, fw paddle_bench 0.2',
  'stats frames 10, late 0, maxLate 3 us, acq avg 120 max 140 us, ringDrop 0, notifyFail 0, hallCrc 0, sent 10, uptime 5 s',
];

final class _MemOut implements RecordingOutput {
  final b = BytesBuilder();
  bool closed = false;
  @override
  void add(List<int> bytes) => b.add(bytes);
  @override
  Future<void> close() async => closed = true;
}

void main() {
  test('recording to any RecordingOutput (web keeps it in the browser)', () async {
    final out = _MemOut();
    final w = RecordingWriter.open(
      out,
      RecordingHeader(
        startedAt: DateTime(2026, 12, 6),
        device: 'PADDLE-NODE-DEMO',
        name: 'mem',
        config: const PaddleConfig(),
      ),
      fileName: '20261206-000000.pbr',
    );
    w.add(PaddlePacket.encode([PaddleSample(7, 1000, Int16List(12), 0x0F)]));
    w.add(PaddlePacket.encode([PaddleSample(8, 11000, Int16List(12)..[0] = 100, 0x0F)]));
    await w.close();
    expect(out.closed, isTrue);
    expect(w.file, isNull);
    final d = RecordingData.decode(out.b.toBytes());
    expect(d.header.name, 'mem');
    expect(d.length, 2);
    expect(d.rawAt(0, 1), 100);
    // A rewritten header (rename) keeps the data readable.
    final h2 = RecordingWriter.headerBytes(
      RecordingHeader(startedAt: d.header.startedAt, device: 'x', name: 'renamed', config: d.header.config),
    );
    final hl = ByteData.sublistView(out.b.toBytes()).getUint32(4, Endian.little);
    final again = Uint8List.fromList([...h2, ...out.b.toBytes().sublist(8 + hl)]);
    expect(RecordingData.decode(again).header.name, 'renamed');
    expect(RecordingData.decode(again).length, 2);
  });

  test('packet round trip and flags', () {
    final s = [sample(65534, 100), sample(65535, 1100, flags: 0x06), sample(0, 2100)];
    final p = PaddlePacket.encode(s);
    expect(p.length, 4 + 3 * 29);
    final d = PaddlePacket.decode(p);
    expect(d.map((e) => e.seq), [65534, 65535, 0]);
    expect(d[1].tUs, 1100);
    expect(d[1].raw, s[1].raw);
    expect(d[1].magOn, isFalse);
    expect(d[1].has(9), isFalse);
    expect(d[1].has(4), isTrue);
    expect(() => PaddlePacket.decode(Uint8List.sublistView(p, 0, 40)), throwsA(isA<PaddleFormatException>()));
  });

  test('stats decode', () {
    final b = ByteData(52);
    for (var i = 0; i < 11; i++) {
      b.setUint32(4 * i, i + 1, Endian.little);
    }
    b.setUint16(44, 1000, Endian.little);
    b.setUint16(46, 8000, Endian.little);
    b.setUint16(48, 247, Endian.little);
    b.setUint16(50, 12, Endian.little);
    final s = PaddleStats.decode(b.buffer.asUint8List());
    expect(s.frames, 1);
    expect(s.uptimeMs, 11);
    expect(s.rateHz, 1000);
    expect(s.spiKhz, 8000);
    expect(s.mtu, 247);
    expect(s.intervalMs, 15);
  });

  test('status parse v0.2 and v0.1', () {
    final c = PaddleConfig.parseStatus(statusV2);
    expect(c.rateHz, 500);
    expect(c.spiKhz, 4000);
    expect(c.txDbm, 4);
    expect(c.magOn, isFalse);
    expect(c.usbPowered, isTrue);
    expect(c.hasRanges, isTrue);
    expect(c.hallAvg, 8);
    expect(c.hallRangeMt, 75);
    expect(c.accFsG, 4);
    expect(c.gyroFsDps, 500);
    expect(c.imuOdrHz, 833);
    expect(c.firmware, 'paddle_bench 0.2');
    final old = PaddleConfig.parseStatus(statusV2.where((l) => !l.startsWith('rng')));
    expect(old.hasRanges, isFalse);
    expect(old.hallRangeMt, 150);
    expect(old.accFsG, 16);
    expect(PaddleConfig.fromJson(c.toJson()).hallRangeMt, 75);
  });

  test('status parse v0.3 hall channels and oversampling', () {
    final lines = [...statusV2, 'hal2 axes xz, os 8x, os_eff 2x'];
    final c = PaddleConfig.parseStatus(lines);
    expect(c.hasHallOs, isTrue);
    expect(c.hallAxes, 'xz');
    expect(c.hallOs, 8);
    expect(c.hallOsEff, 2);
    final back = PaddleConfig.fromJson(c.toJson());
    expect(back.hallAxes, 'xz');
    expect(back.hallOsEff, 2);
    expect(PaddleConfig.parseStatus(statusV2).hasHallOs, isFalse);
  });

  test('format 1 packets carry the chip temperature', () {
    final s = PaddleSample(7, 1234, Int16List.fromList(List.generate(12, (c) => c)), 0x8F, 17522 + 60);
    final p = PaddlePacket.encode([s, s], withTemp: true);
    expect(p.length, 4 + 2 * 31);
    final d = PaddlePacket.decode(p);
    expect(d[1].tempC, closeTo(26, 1e-9));
    expect(d[0].has(0), isTrue);
    final plain = PaddlePacket.decode(PaddlePacket.encode([s]));
    expect(plain.single.hasTemp, isFalse); // format 0 has no temperature, bit 7 ignored
    final c = PaddleConfig.parseStatus([...statusV2, 'hal2 axes xyz, os 4x, os_eff 4x, tc ndfeb, xtemp on']);
    expect(c.hasTempco, isTrue);
    expect(c.hallTempco, 'ndfeb');
    expect(c.xtemp, isTrue);
    expect(PaddleConfig.fromJson(c.toJson()).hallTempco, 'ndfeb');
    expect(PaddleConfig.parseStatus([...statusV2, 'hal2 axes xyz, os 4x, os_eff 4x']).hasTempco, isFalse);
  });

  test('disabled hall channel is not a measurement', () {
    final s = sample(0, 0, flags: 0x0F | 0x20); // Y off
    expect(s.has(0), isTrue);
    expect(s.has(1), isFalse);
    expect(s.has(2), isTrue);
    expect(s.has(3), isTrue);
    expect(sample(0, 0).has(1), isTrue);
  });

  test('smoothing and noise statistics', () {
    expect(Smoothing.boxcarLength(100, 0), 1);
    expect(Smoothing.boxcarLength(100, 10), 4);
    expect(Smoothing.boxcarLength(100, 5), 9);
    expect(Smoothing.boxcarLength(10, 20), 1);
    final v = <double?>[1, 3, null, 5, 7];
    expect(Smoothing.boxcar(v, 2), [1, 2, null, 4, 6]);
    expect(Smoothing.boxcar(v, 1), same(v));
    final m = MeanSd.of([2, 4, 4, 4, 5, 5, 7, 9])!;
    expect(m.mean, 5);
    expect(m.sd, closeTo(2.138, 1e-3));
    expect(m.peakToPeak, 7);
    expect(MeanSd.of(const []), isNull);
    // Averaging 16 independent values cuts white noise ~4x.
    final r = math.Random(1);
    double g() => math.sqrt(-2 * math.log(1 - r.nextDouble())) * math.cos(2 * math.pi * r.nextDouble());
    final raw = List<double?>.generate(20000, (_) => g());
    final sm = Smoothing.boxcar(raw, 16).skip(16).cast<double>();
    expect(MeanSd.of(sm)!.sd, closeTo(0.25, 0.03));
  });

  test('unit scales', () {
    const s = Scales();
    expect(s.hall * 32768, closeTo(150, 1e-9));
    expect(s.acc * 2049, closeTo(1.0, 0.001)); // 0.488 mg/LSB
    expect(s.gyro, closeTo(0.07, 1e-12));
    expect(const Scales(gyroFsDps: 125).gyro, closeTo(0.004375, 1e-12));
    expect(s.factor(10), 0.15);
  });

  test('sequence gaps vs counter restarts', () {
    final g = WrappingSequenceTracker();
    for (final s in [10, 11, 14, 15, 0, 1, 2]) {
      g.accept(s);
    }
    expect(g.missing, 2);
    expect(g.restarts, 1);
    final w = WrappingSequenceTracker();
    for (final s in [65534, 65535, 0, 1]) {
      w.accept(s);
    }
    expect(w.missing, 0);
    expect(w.restarts, 0);
  });

  test('time unwrap', () {
    final u = TimeUnwrapper();
    expect(u.unwrap(0xFFFFFF00), 0xFFFFFF00);
    expect(u.unwrap(0x10), 0x100000010);
  });

  test('live buffer ring and lowerBound', () {
    final b = LiveBuffer(5);
    for (var i = 0; i < 8; i++) {
      b.add(sample(i, 1000000 + i * 10000));
    }
    expect(b.length, 5);
    expect(b.t(0), closeTo(0.03, 1e-9));
    expect(b.latestT, closeTo(0.07, 1e-9));
    expect(b.lowerBound(0.05), 2);
    expect(b.raw(4, 1), -500);
  });

  test('recording mixes plain and temperature packets', () async {
    final dir = await Directory.systemTemp.createTemp('pbr');
    final w = await RecordingWriter.create(
      File('${dir.path}/t.pbr'),
      RecordingHeader(
        startedAt: DateTime(2026, 12, 4),
        device: 'PADDLE-BENCH',
        name: 't',
        config: PaddleConfig.parseStatus(statusV2),
      ),
    );
    w.add(PaddlePacket.encode([sample(0, 0)]));
    final hot = PaddleSample(1, 1000, Int16List(12), 0x8F, 17522 + 120);
    w.add(PaddlePacket.encode([hot], withTemp: true));
    await w.close();
    final d = RecordingData.decode(await w.file!.readAsBytes());
    expect(d.length, 2);
    expect(d.tempC(0), isNull);
    expect(d.tempC(1), closeTo(27, 1e-9));
    final csv = StringBuffer();
    d.writeCsv(csv);
    final lines = csv.toString().trim().split('\n');
    expect(lines[3], endsWith('hall_crc_ok,hall_temp_C'));
    expect(lines[4], endsWith(','));
    expect(lines[5], endsWith(',27.00'));
    await dir.delete(recursive: true);
  });

  test('recording write/read/csv incl. truncated tail', () async {
    final dir = await Directory.systemTemp.createTemp('pbr');
    final cfg = PaddleConfig.parseStatus(statusV2);
    final w = await RecordingWriter.create(
      File('${dir.path}/a.pbr'),
      RecordingHeader(startedAt: DateTime(2026, 12, 4, 10), device: 'PADDLE-BENCH', name: 'test', config: cfg),
    );
    w.add(PaddlePacket.encode([sample(0, 0), sample(1, 2000)]));
    w.add(PaddlePacket.encode([sample(3, 6000, flags: 0x06)])); // one lost, mag off
    await w.close();
    expect(w.samples, 3);
    final bytes = await w.file!.readAsBytes();
    final d = RecordingData.decode(bytes);
    expect(d.length, 3);
    expect(d.missing, 1);
    expect(d.header.name, 'test');
    expect(d.header.config.hallRangeMt, 75);
    expect(d.t[2], closeTo(0.006, 1e-9));
    expect(d.has(9, 2), isFalse);
    expect(d.value(0, 0), closeTo(-600 * 75 / 32768, 1e-9));
    final csv = StringBuffer();
    d.writeCsv(csv);
    final lines = csv.toString().trim().split('\n');
    expect(lines[3], startsWith('t_s,seq,hall_x_mT'));
    expect(lines.length, 4 + 3);
    expect(lines.last.split(',').sublist(11, 14), ['', '', '']); // mag empty, not zero
    final cut = RecordingData.decode(Uint8List.sublistView(bytes, 0, bytes.length - 10));
    expect(cut.truncated, isTrue);
    expect(cut.length, 2);
    await dir.delete(recursive: true);
  });

  test('session reads config, counts data, blocks params while recording', () async {
    final t = FakeTransport();
    t.reply = (c) => c == 'status' ? statusV2.join('\r\n') : (c.startsWith('bogus') ? 'error: try help' : 'ok');
    final s = PaddleSession(t, deviceName: 'PADDLE-BENCH');
    await s.start();
    expect(s.config.rateHz, 500);
    t.dataCtl.add(PaddlePacket.encode([sample(0, 0), sample(1, 2000)]));
    t.dataCtl.add(PaddlePacket.encode([sample(5, 10000)]));
    expect(s.received, 3);
    expect(s.gaps.missing, 3);
    expect(await s.setRate(200), isTrue);
    expect(t.sent, containsAllInOrder(['rate 200', 'status']));
    expect(await s.command('bogus'), isFalse);
    expect(s.lastError, contains('error'));
    expect(s.zeroHall(), isTrue);
    expect(s.hallZero![0], -600);
    // Only Z converted (paddle_bench 0.3 `hallaxes z`): zeroing still works on Z.
    s.clearHallZero();
    s.live.clear();
    t.dataCtl.add(PaddlePacket.encode([sample(6, 12000, flags: 0x0F | 0x10 | 0x20)]));
    expect(s.zeroHall(), isTrue);
    expect(s.hallZero, [0.0, 0.0, -400.0]);
    final dir = await Directory.systemTemp.createTemp('pbr');
    await s.startRecording(dir, '');
    expect(await s.setRate(100), isFalse);
    expect(s.lastError, contains('录制中'));
    await s.rawCommand('hallrange 300');
    expect(t.sent.last, isNot('hallrange 300'));
    await s.rawCommand('led red');
    expect(t.sent.last, 'led red');
    t.dataCtl.add(PaddlePacket.encode([sample(0, 0)]));
    final f = await s.stopRecording();
    expect(RecordingData.decode(await f!.readAsBytes()).length, 1);
    // A range change drops the live history and the Hall zero point.
    final before = s.live.length;
    expect(before, greaterThan(0));
    t.reply = (c) => c == 'status' ? statusV2.join('\r\n').replaceFirst('range 75 mT', 'range 300 mT') : 'ok';
    await s.rawCommand('hallrange 300');
    expect(s.config.hallRangeMt, 300);
    expect(s.live.length, 0);
    expect(s.hallZero, isNull);
    await t.close();
    await Future<void>.delayed(Duration.zero);
    expect(s.connected, isFalse);
    s.dispose();
    await dir.delete(recursive: true);
  });
}
