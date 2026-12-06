import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:paddle_link/paddle_link.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'store.dart';

const where = '手机';

Future<Directory> _dir() async {
  final d = Directory('${(await getApplicationDocumentsDirectory()).path}/recordings');
  await d.create(recursive: true);
  return d;
}

Future<List<SavedRecording>> list() async {
  final d = await _dir();
  final out = <SavedRecording>[];
  await for (final f in d.list()) {
    if (f is! File || !f.path.endsWith(Pbr.ext)) continue;
    final name = f.uri.pathSegments.last;
    try {
      final raf = await f.open();
      final head = await raf.read(64 * 1024);
      await raf.close();
      out.add(SavedRecording(f.path, name, RecordingData.readHeader(head), await f.length()));
    } catch (_) {
      out.add(SavedRecording(f.path, name, null, await f.length()));
    }
  }
  out.sort((a, b) => b.fileName.compareTo(a.fileName));
  return out;
}

Future<Object> open(String fileName) async => File('${(await _dir()).path}/$fileName');

Future<RecordingData> load(SavedRecording r) {
  final path = r.id;
  return Isolate.run(() => RecordingData.decode(File(path).readAsBytesSync()));
}

Future<Uint8List> bytes(SavedRecording r) => File(r.id).readAsBytes();

/// Writes a CSV next to the cache (off the UI thread) and shares it.
Future<void> exportCsv(SavedRecording r) async {
  final tmp = await getTemporaryDirectory();
  final src = r.id;
  final out = '${tmp.path}/${RecordingStore.csvName(r)}';
  await Isolate.run(() async {
    final d = RecordingData.decode(File(src).readAsBytesSync());
    final sink = File(out).openWrite();
    d.writeCsv(sink);
    await sink.flush();
    await sink.close();
  });
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(out, mimeType: 'text/csv')],
      subject: r.title,
    ),
  );
}

Future<void> exportRaw(SavedRecording r) => SharePlus.instance.share(
  ShareParams(
    files: [XFile(r.id, mimeType: 'application/octet-stream')],
    subject: r.title,
  ),
);

Future<void> rename(SavedRecording r, String name) async {
  final f = File(r.id);
  final bytes = await f.readAsBytes();
  final h = RecordingData.readHeader(bytes);
  final hl = ByteData.sublistView(bytes).getUint32(4, Endian.little);
  final tmp = File('${f.path}.tmp');
  final sink = tmp.openWrite();
  sink.add(
    RecordingWriter.headerBytes(
      RecordingHeader(
        startedAt: h.startedAt,
        device: h.device,
        name: name,
        config: h.config,
        calibration: h.calibration,
      ),
    ),
  );
  sink.add(bytes.sublist(8 + hl));
  await sink.close();
  await tmp.rename(f.path);
}

Future<void> delete(SavedRecording r) => File(r.id).delete();

const canImport = false;

Future<int> pickAndImport() async => 0;
