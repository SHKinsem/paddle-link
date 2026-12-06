import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:paddle_link/paddle_link.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

// Firmware vector from xiao-nrf52840-firmware tests/test_paddle_pack.py (made by node_pack.h, 0.6.2).
const fwHex =
    'b203feff0f0000b0035604bd019efeb6bf43014d0501072205c701670015a0948087006c804b001fc00ac035405fc07a4090c093408dc07bc0a87ee41e1a3b5b58f7522082c6070b6b3a0d6d1465050123623ca942458b111f1fd49633beb7d6332b48c21270202a292584b24d3b39e93285ca8f11171f7acc19156ad704d0121a25083a6449546957a9508ba2504a4aa9216a24d151433885bd576494319e37211e152a56ac426f62042001878f2b59d1ece562540981929a26ab292e211fb5e39631a637d63021684293712632092583536e449a789932c5c7088a1041ea8c1a1551e1429a29097c643d56ee967e26fe0b54f1';
const fwExpect = [
  ([0, 944, 1110, 445, -354, -16458, 323, 1357, 1793, 1314, 455, 103], 21),
  ([297, 1063, 948, 143, -512, -16330, 616, 1553, 1703, 1028, 234, 145], 21),
  ([568, 1101, 715, -139, -592, -16127, 913, 1667, 1537, 726, 81, 279], 21),
  ([784, 1050, 441, -387, -579, -15872, 1182, 1700, 1301, 445, 5, 485], 21),
  ([935, 909, 145, -569, -483, -15580, 1394, 1644, 1024, 200, 23, 742], 21),
  ([997, 701, -149, -673, -303, -15284, 1540, 1499, 728, 22, 124, 1036], 21),
  ([975, 434, -408, -695, -60, -15003, 1598, 1287, 434, -76, 308, 1331], 21),
  ([867, 143, -618, -622, 218, -14767, 1571, 1019, 177, -93, 554, 1610], 21),
  ([676, -151, -749, -472, 519, -14600, 1458, 726, -27, -16, 835, 1844], 21),
  ([430, -428, -795, -248, 804, -14508, 1263, 432, -154, 138, 1136, 2006], 129),
  ([141, -653, -757, 24, 1058, -14510, 1015, 156, -195, 365, 1420, 2093], 21),
  ([-155, -816, -629, 317, 1254, -14595, 724, -64, -153, 640, 1671, 2086], 21),
  ([-438, -891, -431, 614, 1368, -14761, 427, -222, -19, 934, 1863, 1996], 21),
  ([-686, -878, -171, 878, 1401, -14997, 146, -293, 181, 1230, 1973, 1826], 21),
  ([-32768, -782, 120, 1095, 1340, -15274, -98, -275, 443, 1492, 2001, 1587], 21),
];

void main() {
  test('firmware 0.6.2 vector decodes exactly; encoder matches byte for byte', () {
    final p = hex(fwHex);
    final s = HubPacket.decode(p);
    expect(s.length, fwExpect.length);
    for (var i = 0; i < s.length; i++) {
      expect(s[i].slot, 3);
      expect(s[i].seq, (0xFFFE + i) & 0xFFFF);
      expect(s[i].raw.toList(), fwExpect[i].$1, reason: 'sample $i');
      expect(s[i].flags, fwExpect[i].$2);
    }
    final vals = Int16List.fromList([for (final e in fwExpect) ...e.$1]);
    final flags = Uint8List.fromList([for (final e in fwExpect) e.$2]);
    expect(PackCodec.encode(vals, flags, fwExpect.length), Uint8List.sublistView(p, 5));
  });

  test('round trip incl. full-scale jumps, 1..16 samples; truncation throws', () {
    var seed = 7;
    int rnd(int m) => (seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF) % m;
    for (final n in [1, 2, 3, 5, 15, 16]) {
      final vals = Int16List(n * 12), flags = Uint8List(n);
      for (var i = 0; i < n; i++) {
        for (var c = 0; c < 12; c++) {
          vals[i * 12 + c] = rnd(65536) - 32768;
        }
        flags[i] = i % 4 == 0 ? rnd(256) : flags[i > 0 ? i - 1 : 0];
      }
      if (n > 3) {
        vals[12 * 2] = 32767;
        vals[12 * 3] = -32768;
      }
      final enc = PackCodec.encode(vals, flags, n);
      final v2 = Int16List(n * 12), f2 = Uint8List(n);
      PackCodec.decode(enc, n, v2, f2);
      expect(v2, vals);
      expect(f2, flags);
    }
    final p = hex(fwHex);
    expect(() => HubPacket.decode(Uint8List.sublistView(p, 0, 20)), throwsA(isA<PaddleFormatException>()));
    expect(() => HubPacket.decode(Uint8List.fromList([0xB2, 0])), throwsA(isA<PaddleFormatException>()));
  });

  test('0.5.x uncompressed hub packets still decode', () {
    final p = Uint8List(1 + 2 * 28);
    final b = ByteData.sublistView(p);
    p[0] = 2;
    for (var k = 0; k < 2; k++) {
      final o = 1 + 28 * k;
      p[o] = 4;
      b.setUint16(o + 1, 65535 + k & 0xFFFF, Endian.little);
      for (var j = 0; j < 12; j++) {
        b.setInt16(o + 3 + 2 * j, -100 * j + k, Endian.little);
      }
      p[o + 27] = 0x0F;
    }
    final s = HubPacket.decode(p);
    expect(s.map((x) => x.seq), [65535, 0]);
    expect(s[1].raw[11], -1099);
    expect(s[0].slot, 4);
    expect(s[0].has(0), isTrue);
    expect(() => HubPacket.decode(Uint8List.sublistView(p, 0, 30)), throwsA(isA<PaddleFormatException>()));
  });

  test('rxinfo line', () {
    final i = RemoteNodeInfo.parse(
      'rxinfo 2 PADDLE-NODE-3041 rate 100 hall 150 acc 32 gyro 2000 bat 3920 temp 24.1 status 0x23 '
      'rssi -52 pkts 120 samples 1200 lost 3 dup 0 ooo 0 resync 1 overflow 0 age 20',
    )!;
    expect(i.slot, 2);
    expect(i.name, 'PADDLE-NODE-3041');
    expect(i.rateHz, 100);
    expect(i.batMv, 3920);
    expect(i.tempC, 24.1);
    expect(i.healthOk && i.hasCal && i.dso32, isTrue);
    expect(i.charging, isFalse);
    expect(i.rssi, -52);
    expect(i.lost, 3);
    expect(i.scales.accFsG, 32);
    expect(
      RemoteNodeInfo.parse('rxinfo 0 X rate 50 hall 150 acc 16 gyro 2000 bat 0 temp - status 0x01')!.tempC,
      isNull,
    );
    expect(RemoteNodeInfo.parse('remote: 1 node(s) heard'), isNull);
  });

  test('decode benchmark: 22 boards x 100 Hz', () {
    PackBenchResult.run(seconds: 2); // warm up the JIT
    final r = PackBenchResult.run(nodes: 22, rateHz: 100, seconds: 30);
    // ignore: avoid_print
    print(
      'pack decode: ${r.samples} samples in ${r.elapsed.inMilliseconds} ms, '
      '${r.nsPerSample.toStringAsFixed(0)} ns/sample, ${r.bytesPerSample.toStringAsFixed(1)} B/sample, '
      'CPU ${(r.cpuShare(30) * 100).toStringAsFixed(3)} % of one core',
    );
    expect(r.cpuShare(30), lessThan(0.05));
  });

  test('session on a hub: forwarded samples, remote list, readings', () async {
    final t = FakeHub();
    final s = PaddleSession(t, deviceName: 'PADDLE-NODE-1188');
    await s.start();
    expect(s.isHub, isTrue);
    expect(t.sent, contains('remote'));
    expect(s.remotes[3]!.name, 'PADDLE-NODE-3041');
    expect(s.log.where((l) => l.contains('rxinfo')), isEmpty); // polling stays out of the console log
    final got = <RemoteReading>[];
    final sub = s.remoteReadings.listen(got.add);
    t.remoteCtl.add(hex(fwHex)); // slot 3, seq 0xFFFE.. (15 samples)
    // Next block skips 2 samples (lost on the link).
    final vals = Int16List(2 * 12), flags = Uint8List(2)..fillRange(0, 2, 0x0F);
    final next = PackCodec.encode(vals, flags, 2);
    t.remoteCtl.add(Uint8List.fromList([0xB2, 3, 15, 0, 2, ...next]));
    t.remoteCtl.add(Uint8List.fromList([0xB2, 3])); // malformed: counted, ignored
    await Future<void>.delayed(Duration.zero);
    final r = s.remotes[3]!;
    expect(r.received, 17);
    expect(r.gaps.missing, 2);
    expect(s.remoteBadPackets, 1);
    expect(got.length, 17);
    expect(got[1].reading.tUs - got[0].reading.tUs, 10000); // 100 Hz
    expect(got[15].reading.tUs - got[14].reading.tUs, 30000); // 2 lost
    expect(got[0].name, 'PADDLE-NODE-3041');
    expect(got[0].reading.accG[2], closeTo(-16458 * const Scales(accFsG: 32).acc, 1e-9)); // ±32 g from rxinfo
    expect(r.live.length, 17);
    await sub.cancel();
    s.dispose();
  });
}

final class FakeHub implements PaddleHubTransport {
  final consoleCtl = StreamController<Uint8List>.broadcast(sync: true);
  final dataCtl = StreamController<Uint8List>.broadcast(sync: true);
  final remoteCtl = StreamController<Uint8List>.broadcast(sync: true);
  final gone = Completer<void>();
  final sent = <String>[];

  @override
  Stream<Uint8List> get console => consoleCtl.stream;
  @override
  Stream<Uint8List> get data => dataCtl.stream;
  @override
  Stream<Uint8List> get remote => remoteCtl.stream;
  @override
  Future<void> get disconnected => gone.future;
  @override
  Future<void> writeConsole(Uint8List bytes) async {
    final cmd = String.fromCharCodes(bytes).trim();
    sent.add(cmd);
    final reply = switch (cmd) {
      'status' => [
        'cfg rate 100 Hz, spi 1000 kHz, timing precise, acq on, stream on, tx 0 dBm',
        'rng hall avg 32x range 150 mT, acc 16 g, gyro 2000 dps, odr 208 Hz, fw paddle_node 0.6.2',
        'link hub, slots 4, frames 100, rx 90, crcErr 0, nodes 1, fwd off, adv on (auto)',
        'stats frames 0, late 0',
      ],
      'remote' => [
        'rxinfo 3 PADDLE-NODE-3041 rate 100 hall 150 acc 32 gyro 2000 bat 3920 temp 24.1 status 0x23 '
            'rssi -52 pkts 120 samples 1200 lost 0 dup 0 ooo 0 resync 0 overflow 0 age 20',
        'remote: 1 node(s) heard',
      ],
      _ => ['ok'],
    };
    scheduleMicrotask(() => consoleCtl.add(Uint8List.fromList('${reply.join('\r\n')}\r\n'.codeUnits)));
  }

  @override
  Future<Uint8List> readStats() async => Uint8List(52);
  @override
  Future<void> close() async {
    if (!gone.isCompleted) gone.complete();
  }
}
