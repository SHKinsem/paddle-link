import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';

/// A paddle_node 0.4.0 board as far as the console goes. Lines copied from the
/// firmware's printf formats.
final class FakeNode implements PaddleTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();
  final sent = <String>[];
  bool calValid = true, editPending = false, v05 = false;
  double b0x = 10;
  String axes = 'xyz';

  List<String> get status => [
    'cfg rate 100 Hz, spi 1000 kHz, timing precise, acq on, stream on, tx 0 dBm',
    'pwr hall on, imu on, mag on, nor on (last apply ok), usb yes',
    'ble connected, mtu 247, interval 12 x1.25 ms',
    'rng hall avg 32x range 150 mT, acc 16 g, gyro 2000 dps, odr 208 Hz, fw paddle_node 0.4.0',
    'hal2 axes $axes, os 1x, os_eff 1x, tc off, xtemp on',
    'node PADDLE-NODE-1A2B, boots 12, saved yes, health ok (imu ok, hall FAIL), checks 340, bad 2, reinit 1, temp 24.3 C'
        '${v05 ? ', imu lsm6dso32 (detected)' : ''}',
    calValid ? 'cal id 20261204, outputs bendA - twist, unit kg, tref 23.50 C' : 'cal none',
    if (v05) 'bat 3.921 V ~70 %, charging yes, usb yes, ntc cell 24.1 C, ntc mag not fitted',
    if (v05) 'link node, slot 2+1, locked, beacons 100, missed 0, sent 10, acked 10, backlog 0, dropped 0, adv on',
    'stats frames 10, late 0, maxLate 3 us, acq avg 120 max 140 us, ringDrop 0, notifyFail 0, hallCrc 0, sent 10, uptime 5 s',
  ];

  List<String> get calShow => [
    'active: ${calValid ? 'valid' : 'not saved'}, id ${calValid ? 20261204 : 0}, unit ${calValid ? 'kg' : '-'}',
    '  m 0 bendA: 0.001 0 0',
    '  m 1 -: 0 0.002 0',
    '  m 2 twist: 0 0 -0.0005',
    '  b0 ${b0x.toStringAsFixed(2)} -20.00 30000.00 uT, tc 1 0 0 uT/C, tref 23.50 C',
    if (editPending) ...[
      'edit (unsaved, "cal save" to keep): not saved, id 0, unit -',
      '  m 0 -: 9 9 9',
      '  m 1 -: 0 0 0',
      '  m 2 -: 0 0 0',
      '  b0 1.00 1.00 1.00 uT, tc 0 0 0 uT/C, tref 25.00 C',
    ],
  ];

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Future<void> get disconnected => gone.future;

  void say(List<String> lines) =>
      scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList('${lines.join('\r\n')}\r\n'.codeUnits)));

  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    sent.add(cmd);
    if (cmd == 'status') return say(status);
    if (cmd == 'cal show') return say(calShow);
    if (cmd == 'cal zero') {
      if (axes != 'xyz') return say(['error: needs acq on, hall on, hallaxes xyz']);
      say(['zeroing: keep the paddle still for 2 s']);
      Timer(const Duration(milliseconds: 50), () {
        b0x = 111;
        say(['cal zero saved: b0 111.00 -20.00 30000.00 uT, tref 24.10 C (200 samples)']);
      });
      return;
    }
    say(['ok']);
  }

  @override
  Future<Uint8List> readStats() async => Uint8List(52);
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}

PaddleSample hall(int seq, int tUs, int x, int y, int z, {int flags = 0x8F, int temp = 17522 + 60}) =>
    PaddleSample(seq, tUs, Int16List.fromList([x, y, z, 0, 0, 2048, 0, 0, 0, 10, 0, 0]), flags, temp);

void main() {
  test('board kind from name and firmware', () {
    expect(PaddleBoardKind.fromName('PADDLE-NODE-1A2B'), PaddleBoardKind.node);
    expect(PaddleBoardKind.fromName('PADDLE-BENCH'), PaddleBoardKind.bench);
    expect(PaddleBoardKind.fromName('PADDLE-LAB-HUB'), PaddleBoardKind.lab);
    expect(PaddleBoardKind.fromName(null), PaddleBoardKind.unknown);
    expect(PaddleBoardKind.lab.streams, isFalse);
    expect(PaddleBoardKind.fromFirmware('paddle_node 0.4.0'), PaddleBoardKind.node);
  });

  test('node and cal status lines', () {
    final f = FakeNode();
    final n = NodeStatus.parse(f.status)!;
    expect(n.name, 'PADDLE-NODE-1A2B');
    expect(n.boots, 12);
    expect(n.settingsSaved, isTrue);
    expect(n.healthOk && n.imuOk, isTrue);
    expect(n.hallOk, isFalse);
    expect([n.checks, n.bad, n.reinits], [340, 2, 1]);
    expect(n.tempC, 24.3);
    expect(
      NodeStatus.parse([
        'node X, boots 1, saved no, health FAIL (imu FAIL, hall ok), checks 0, bad 0, reinit 0, temp - C',
      ])!.tempC,
      isNull,
    );
    final c = CalSummary.parse(f.status)!;
    expect(c.valid, isTrue);
    expect(c.outputs, ['bendA', '-', 'twist']);
    expect(c.unit, 'kg');
    expect(c.tref, 23.5);
    expect(CalSummary.parse(['cal none'])!.valid, isFalse);
    expect(CalSummary.parse(['cfg rate 100 Hz']), isNull);
    expect(NodeStatus.parse(['cfg rate 100 Hz']), isNull);
  });

  test('cal show parse, apply, commands and json', () {
    final f = FakeNode()..editPending = true;
    final c = PaddleCalibration.parseShow(f.calShow)!;
    expect(c.valid, isTrue);
    expect(c.id, 20261204);
    expect(c.names, ['bendA', '', 'twist']);
    expect(c.unit, 'kg');
    expect(c.m, [0.001, 0, 0, 0, 0.002, 0, 0, 0, -0.0005]); // active block, not the edit block
    expect(c.b0, [10, -20, 30000]);
    expect(c.tc, [1, 0, 0]);
    expect(c.outputNames, ['bendA', 'out2', 'twist']);
    // out = M (B - B0 - TC (T - TREF))
    final o = c.apply([1010, 980, 32000], 25.5);
    expect(o[0], closeTo(0.001 * (1000 - 2), 1e-9));
    expect(o[1], closeTo(0.002 * 1000, 1e-9));
    expect(o[2], closeTo(-0.0005 * 2000, 1e-9));
    expect(c.apply([1010, 980, 32000], null)[0], closeTo(1.0, 1e-9));
    // Raw codes at ±150 mT: 1 code = 150000/32768 µT.
    final s = hall(0, 0, 32768 ~/ 150, 0, 0); // ≈ 1000 µT, temp 26 °C
    expect(c.applySample(s, 150)![0], closeTo(0.001 * (218 * 150000 / 32768 - 10 - 2.5), 1e-9));
    expect(c.applySample(hall(0, 0, 1, 2, 3, flags: 0x8F | 0x20), 150), isNull);
    expect(c.toCommands(), [
      'cal new',
      'cal m 0 0.001 0 0',
      'cal m 1 0 0.002 0',
      'cal m 2 0 0 -0.0005',
      'cal b0 10 -20 30000',
      'cal tc 1 0 0',
      'cal tref 23.5',
      'cal name 0 bendA',
      'cal name 2 twist',
      'cal unit kg',
      'cal id 20261204',
      'cal save',
    ]);
    final back = PaddleCalibration.fromJson(c.toJson());
    expect(back.m, c.m);
    expect(back.names, c.names);
    expect(back.tref, c.tref);
    expect(PaddleCalibration.parseShow(['cal none']), isNull);
  });

  test('session on a node: status, calibration, readings, zero, save', () async {
    final t = FakeNode();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1A2B');
    await s.start();
    expect(s.kind, PaddleBoardKind.node);
    expect(s.node!.boots, 12);
    expect(s.calSummary!.valid, isTrue);
    expect(s.calibration!.b0[0], 10);
    expect(t.sent, ['status', 'cal show']);

    final got = <PaddleReading>[];
    final raw = <PaddleSample>[];
    final sub = s.readings.listen(got.add);
    final sub2 = s.samples.listen(raw.add);
    t.dataCtl.add(PaddlePacket.encode([hall(0, 4294967000, 2184, 0, 0), hall(1, 704, 2184, 0, 0)], withTemp: true));
    t.dataCtl.add(PaddlePacket.encode([hall(2, 10704, 0, 0, 0, flags: 0x8F | 0x20)], withTemp: true));
    await Future<void>.delayed(Duration.zero);
    expect(raw.length, 3);
    expect(got.length, 3);
    expect(got.map((r) => r.tUs), [0, 1000, 11000]); // across the u32 wrap
    expect(got[0].hallMt[0], closeTo(2184 * 150 / 32768, 1e-9));
    expect(got[0].accG[2], closeTo(2048 * 0.000488, 1e-9));
    expect(got[0].magUt[0], closeTo(1.5, 1e-9));
    expect(got[0].tempC, closeTo(26, 1e-9));
    expect(got[0].outputs![0], closeTo(0.001 * (2184 * 150000 / 32768 - 10 - 2.5), 1e-9));
    expect(got[2].hallMt[1], isNull); // Y off: null, not 0
    expect(got[2].outputs, isNull);
    expect(s.latestOutputs, got[1].outputs);

    expect(await s.calZero(), isTrue, reason: s.lastError);
    expect(s.calibration!.b0[0], 111);
    expect(t.sent, containsAllInOrder(['cal zero', 'status', 'cal show']));

    expect(await s.saveSettings(), isTrue);
    expect(await s.restoreDefaults(), isTrue);
    expect(t.sent, containsAllInOrder(['save', 'status', 'defaults', 'status']));

    t.axes = 'z';
    await s.refreshConfig();
    expect(await s.calZero(), isFalse);
    expect(s.lastError, contains('hallaxes'));

    t.calValid = false;
    await s.refreshConfig();
    expect(s.calSummary!.valid, isFalse);
    expect(s.calibration, isNull);
    expect(s.latestOutputs, isNull);

    await sub.cancel();
    await sub2.cancel();
    s.dispose();
  });

  test('writeCalibration sends the commands and reads back', () async {
    final t = FakeNode();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1A2B');
    await s.start();
    final cal = PaddleCalibration.parseShow(t.calShow)!;
    expect(await s.writeCalibration(cal), isTrue);
    expect(t.sent, containsAllInOrder([...cal.toCommands(), 'status', 'cal show']));
    s.dispose();
  });

  test('recording carries the calibration; CSV gets output columns', () async {
    final t = FakeNode();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1A2B');
    await s.start();
    final dir = await Directory.systemTemp.createTemp('pbr');
    await s.startRecording(dir, 'cal');
    t.dataCtl.add(
      PaddlePacket.encode([hall(0, 0, 2184, 0, 0), hall(1, 1000, 2184, 0, 0, flags: 0x8F | 0x10)], withTemp: true),
    );
    final f = (await s.stopRecording())!;
    final d = RecordingData.decode(await f.readAsBytes());
    expect(d.header.calibration!.id, 20261204);
    final csv = StringBuffer();
    d.writeCsv(csv);
    final lines = csv.toString().trim().split('\n');
    expect(lines.firstWhere((l) => l.startsWith('t_s')), endsWith('hall_temp_C,bendA_kg,out2_kg,twist_kg'));
    final rows = lines.where((l) => !l.startsWith('#') && !l.startsWith('t_s')).toList();
    expect(double.parse(rows[0].split(',')[16]), closeTo(0.001 * (2184 * 150000 / 32768 - 10 - 2.5), 1e-4));
    expect(rows[1].split(',').sublist(16), ['', '', '']); // X off: no outputs
    s.dispose();
    await dir.delete(recursive: true);
  });

  test('paddle_node 0.5 status: imu part, battery, link', () {
    final f = FakeNode()..v05 = true;
    final n = NodeStatus.parse(f.status)!;
    expect(n.tempC, 24.3);
    expect(n.imuPart, 'lsm6dso32');
    expect(n.imuPartHow, 'detected');
    expect(n.isDso32, isTrue);
    expect(NodeStatus.parse(FakeNode().status)!.imuPart, isNull);
    final p = PowerStatus.parse(f.status)!;
    expect(p.volts, 3.921);
    expect(p.percent, 70);
    expect(p.charging && p.usb, isTrue);
    expect(p.noBattery, isFalse);
    expect(p.ntcC, {'cell': 24.1, 'mag': null});
    expect(p.ntcNotes, {'mag': 'not fitted'});
    final none = PowerStatus.parse([
      'bat none (charger output 4.10-4.20 V), charging no, usb yes, ntc cell open, ntc mag not fitted',
    ])!;
    expect(none.noBattery, isTrue);
    expect(none.volts, isNull);
    expect(PowerStatus.parse(['bat trim 1.0160 (raw 3800 mV -> 3861 mV)']), isNull);
    final l = LinkStatus.parse(f.status)!;
    expect(l.role, 'node');
    expect(l.locked, isTrue);
    expect(LinkStatus.parse(['link hub, slots 4, frames 1, rx 0, crcErr 0, nodes 0, fwd off, adv on'])!.role, 'hub');
    expect(LinkStatus.parse(['link off, adv on'])!.role, 'off');
    expect(PowerStatus.parse(FakeNode().status), isNull);
    expect(LinkStatus.parse(FakeNode().status), isNull);
    expect(Scales(accFsG: 32).acc, closeTo(0.000976, 1e-9));
  });

  test('RGB: scaling and the rgb command, allowed while recording', () async {
    expect(RgbColor.scaled(const RgbColor(255, 160, 0), 3), const RgbColor(3, 2, 0));
    expect(RgbColor.scaled(const RgbColor(255, 255, 255), 255), const RgbColor(255, 255, 255));
    expect(RgbColor.scaled(const RgbColor(255, 1, 0), 3), const RgbColor(3, 1, 0)); // a lit channel stays lit
    expect(RgbColor.scaled(const RgbColor(255, 0, 0), 0).isOff, isTrue);
    final t = FakeNode()..v05 = true;
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-3041');
    await s.start();
    expect(s.hasRgb, isTrue);
    expect(s.power!.percent, 70);
    expect(s.link!.role, 'node');
    final dir = await Directory.systemTemp.createTemp('pbr');
    await s.startRecording(dir, '');
    expect(await s.setRgb(const RgbColor(3, 0, 0)), isTrue, reason: s.lastError);
    expect(s.rgb, const RgbColor(3, 0, 0));
    expect(await s.setRgb(const RgbColor(0, 0, 0)), isTrue);
    expect(await s.setRgb(const RgbColor(1, 2, 3), count: 4), isTrue);
    expect(t.sent, containsAllInOrder(['rgb 3 0 0', 'rgb off', 'rgb 1 2 3 4']));
    expect(await s.setRate(200), isFalse); // still locked while recording
    await s.stopRecording();
    s.dispose();
    await dir.delete(recursive: true);
  });
}
