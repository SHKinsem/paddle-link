import 'dart:typed_data';
import 'package:paddle_link/paddle_link.dart';
import 'store_io.dart' if (dart.library.js_interop) 'store_web.dart' as impl;

/// Saved recordings: app documents/recordings/*.pbr on phones, the browser's
/// own storage (IndexedDB) on the web. Exports go to the share sheet on
/// phones and to the browser's downloads on the web.
abstract final class RecordingStore {
  /// Where recordings live, for messages ("手机" / "浏览器").
  static String get where => impl.where;

  static Future<List<SavedRecording>> list() => impl.list();

  /// A [RecordingOutput] (web) or a file (phones) for
  /// [PaddleSession.startRecordingTo].
  static Future<Object> open(String fileName) => impl.open(fileName);

  static Future<RecordingData> load(SavedRecording r) => impl.load(r);

  /// The recording as a PBR1 file.
  static Future<Uint8List> bytes(SavedRecording r) => impl.bytes(r);

  /// Exports the CSV (share sheet on phones, download on the web).
  static Future<void> exportCsv(SavedRecording r) => impl.exportCsv(r);

  /// Shares / downloads the raw .pbr file.
  static Future<void> exportRaw(SavedRecording r) => impl.exportRaw(r);

  /// Renames the recording (stored in the header copy, file name unchanged).
  static Future<void> rename(SavedRecording r, String name) => impl.rename(r, name);

  static Future<void> delete(SavedRecording r) => impl.delete(r);

  /// Web: .pbr files can be imported (e.g. recorded on the phone).
  static bool get canImport => impl.canImport;

  /// Web: opens a file chooser and stores the picked .pbr files.
  static Future<int> pickAndImport() => impl.pickAndImport();

  /// Rough sample count of a recording [bytes] long.
  static int approxSamples(int bytes) => (bytes ~/ (PaddlePacket.sampleBytes + 2)).clamp(0, 1 << 31);

  /// CSV file name for a recording.
  static String csvName(SavedRecording r) => r.fileName.replaceAll(Pbr.ext, '.csv');
}

final class SavedRecording {
  /// File path (phones) or storage key (web).
  final String id;
  final String fileName;
  final RecordingHeader? header;
  final int bytes;
  const SavedRecording(this.id, this.fileName, this.header, this.bytes);

  /// Rough sample count from the size (exact once loaded).
  int get approxSamples => RecordingStore.approxSamples(bytes);
  String get title => header?.name ?? fileName;
}
