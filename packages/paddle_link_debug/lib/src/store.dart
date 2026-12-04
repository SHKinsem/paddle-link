import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:paddle_link/paddle_link.dart';
import 'package:path_provider/path_provider.dart';

/// Saved recordings on the phone (app documents/recordings/*.pbr).
final class RecordingStore {
  static Future<Directory> dir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/recordings');
    await d.create(recursive: true);
    return d;
  }

  static Future<List<SavedRecording>> list() async {
    final d = await dir();
    final out = <SavedRecording>[];
    await for (final f in d.list()) {
      if (f is! File || !f.path.endsWith(Pbr.ext)) continue;
      try {
        final raf = await f.open();
        final head = await raf.read(64 * 1024);
        await raf.close();
        out.add(SavedRecording(f, RecordingData.readHeader(head), await f.length()));
      } catch (_) {
        out.add(SavedRecording(f, null, await f.length()));
      }
    }
    out.sort((a, b) => b.file.path.compareTo(a.file.path));
    return out;
  }

  static Future<RecordingData> load(File f) async {
    final path = f.path;
    return Isolate.run(() => RecordingData.decode(File(path).readAsBytesSync()));
  }

  /// Writes a CSV next to the cache and returns it (runs off the UI thread).
  static Future<File> exportCsv(File f) async {
    final tmp = await getTemporaryDirectory();
    final src = f.path;
    final name = f.uri.pathSegments.last.replaceAll(Pbr.ext, '.csv');
    final out = '${tmp.path}/$name';
    await Isolate.run(() async {
      final d = RecordingData.decode(File(src).readAsBytesSync());
      final sink = File(out).openWrite();
      d.writeCsv(sink);
      await sink.flush();
      await sink.close();
    });
    return File(out);
  }

  /// Renames the recording (stored in the header copy, file name unchanged).
  static Future<void> rename(File f, String name) async {
    final bytes = await f.readAsBytes();
    final h = RecordingData.readHeader(bytes);
    final hl = ByteData.sublistView(bytes).getUint32(4, Endian.little);
    final tmp = File('${f.path}.tmp');
    final w = await RecordingWriter.create(
      tmp,
      RecordingHeader(startedAt: h.startedAt, device: h.device, name: name, config: h.config),
    );
    await w.close();
    final sink = tmp.openWrite(mode: FileMode.append);
    sink.add(bytes.sublist(8 + hl));
    await sink.close();
    await tmp.rename(f.path);
  }
}

final class SavedRecording {
  final File file;
  final RecordingHeader? header;
  final int bytes;
  const SavedRecording(this.file, this.header, this.bytes);

  /// Rough sample count from the size (exact once loaded).
  int get approxSamples => (bytes ~/ (PaddlePacket.sampleBytes + 2)).clamp(0, 1 << 31);
  String get title => header?.name ?? file.uri.pathSegments.last;
}
