import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:paddle_link/paddle_link.dart';
import 'package:web/web.dart' as web;
import 'store.dart';

/// Browser side of [RecordingStore]: recordings live in IndexedDB (they stay
/// when the page is closed or reloaded), saved in chunks every 2 s while
/// recording so a closed tab loses at most the last 2 s. Exports download.

const where = '浏览器';

const _dbName = 'paddle_link', _meta = 'meta', _chunks = 'chunks';
Future<web.IDBDatabase>? _db;

Future<web.IDBDatabase> _open() => _db ??= () {
  final c = Completer<web.IDBDatabase>();
  final r = web.window.indexedDB.open(_dbName, 1);
  r.onupgradeneeded = ((web.Event _) {
    final db = r.result as web.IDBDatabase;
    if (!db.objectStoreNames.contains(_meta)) db.createObjectStore(_meta);
    if (!db.objectStoreNames.contains(_chunks)) db.createObjectStore(_chunks);
  }).toJS;
  r.onsuccess = ((web.Event _) => c.complete(r.result as web.IDBDatabase)).toJS;
  r.onerror = ((web.Event _) => c.completeError('浏览器存储打不开：${r.error?.message}')).toJS;
  // Ask the browser not to evict recordings under storage pressure.
  unawaited(web.window.navigator.storage.persist().toDart.then((_) {}, onError: (_) {}));
  return c.future;
}();

Future<JSAny?> _req(web.IDBRequest r) {
  final c = Completer<JSAny?>();
  r.onsuccess = ((web.Event _) => c.complete(r.result)).toJS;
  r.onerror = ((web.Event _) => c.completeError('浏览器存储出错：${r.error?.message}')).toJS;
  return c.future;
}

Future<web.IDBObjectStore> _store(String name, {bool write = false}) async {
  final db = await _open();
  return db.transaction(name.toJS, write ? 'readwrite' : 'readonly').objectStore(name);
}

String _chunkKey(String id, int i) => '$id/${i.toString().padLeft(6, '0')}';
web.IDBKeyRange _chunkRange(String id) => web.IDBKeyRange.bound('$id/'.toJS, '$id/￿'.toJS);

Future<void> _putMeta(String id, Map<String, Object?> m) async =>
    _req((await _store(_meta, write: true)).put(jsonEncode(m).toJS, id.toJS));

Future<void> _putChunk(String id, int i, Uint8List b) async =>
    _req((await _store(_chunks, write: true)).put(b.toJS, _chunkKey(id, i).toJS));

Future<List<SavedRecording>> list() async {
  final s = await _store(_meta);
  final keys = (await _req(s.getAllKeys()) as JSArray<JSAny?>).toDart;
  final vals = (await _req((await _store(_meta)).getAll()) as JSArray<JSAny?>).toDart;
  final out = <SavedRecording>[];
  for (var i = 0; i < keys.length && i < vals.length; i++) {
    final id = (keys[i] as JSString).toDart;
    final m = (jsonDecode((vals[i] as JSString).toDart) as Map).cast<String, Object?>();
    RecordingHeader? h;
    try {
      h = RecordingHeader.fromJson((m['header'] as Map).cast());
    } catch (_) {}
    out.add(SavedRecording(id, m['file'] as String? ?? '$id${Pbr.ext}', h, (m['bytes'] as num?)?.toInt() ?? 0));
  }
  out.sort((a, b) => b.fileName.compareTo(a.fileName));
  return out;
}

/// Recording output into IndexedDB.
final class _WebOutput implements RecordingOutput {
  final String id, fileName;
  final _buf = BytesBuilder(copy: false);
  int _next = 0, _total = 0;
  RecordingHeader? _header;
  Timer? _timer;
  Future<void> _tail = Future.value();
  _WebOutput(this.id, this.fileName) {
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _flush());
  }

  @override
  void add(List<int> bytes) {
    _buf.add(bytes);
    _total += bytes.length;
    if (_header == null && _total >= 8 && _total < 65536) _tryHeader();
  }

  void _tryHeader() {
    final b = _buf.toBytes();
    try {
      _header = RecordingData.readHeader(b);
    } catch (_) {}
  }

  void _flush() {
    if (_buf.isEmpty) return;
    final chunk = _buf.takeBytes();
    final i = _next++;
    final total = _total;
    _tail = _tail.then((_) async {
      await _putChunk(id, i, chunk);
      await _putMeta(id, {'file': fileName, 'header': _header?.toJson(), 'bytes': total});
    });
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    _flush();
    await _tail;
  }
}

Future<Object> open(String fileName) async {
  final id = fileName.replaceAll(Pbr.ext, '');
  await _open();
  return _WebOutput(id, fileName);
}

Future<Uint8List> bytes(SavedRecording r) async {
  final s = await _store(_chunks);
  final parts = (await _req(s.getAll(_chunkRange(r.id))) as JSArray<JSAny?>).toDart;
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add((p as JSUint8Array).toDart);
  }
  return b.takeBytes();
}

Future<RecordingData> load(SavedRecording r) async => RecordingData.decode(await bytes(r));

void _download(Uint8List data, String name, String mime) {
  final blob = web.Blob([data.toJS].toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  final a = web.HTMLAnchorElement()
    ..href = url
    ..download = name;
  web.document.body!.append(a);
  a.click();
  a.remove();
  Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
}

Future<void> exportCsv(SavedRecording r) async {
  final d = await load(r);
  final sb = StringBuffer();
  d.writeCsv(sb);
  _download(utf8.encode(sb.toString()), RecordingStore.csvName(r), 'text/csv');
}

Future<void> exportRaw(SavedRecording r) async => _download(await bytes(r), r.fileName, 'application/octet-stream');

Future<void> rename(SavedRecording r, String name) async {
  final all = await bytes(r);
  final h = RecordingData.readHeader(all);
  final hl = ByteData.sublistView(all).getUint32(4, Endian.little);
  final nh = RecordingHeader(
    startedAt: h.startedAt,
    device: h.device,
    name: name,
    config: h.config,
    calibration: h.calibration,
  );
  final b = BytesBuilder(copy: false)
    ..add(RecordingWriter.headerBytes(nh))
    ..add(Uint8List.sublistView(all, 8 + hl));
  final data = b.takeBytes();
  await _req((await _store(_chunks, write: true)).delete(_chunkRange(r.id)));
  await _putChunk(r.id, 0, data);
  await _putMeta(r.id, {'file': r.fileName, 'header': nh.toJson(), 'bytes': data.length});
}

Future<void> delete(SavedRecording r) async {
  await _req((await _store(_chunks, write: true)).delete(_chunkRange(r.id)));
  await _req((await _store(_meta, write: true)).delete(r.id.toJS));
}

const canImport = true;

/// Lets the person pick .pbr files (e.g. recorded on the phone) and stores
/// them; returns how many were imported (files that are not PBR1 are skipped).
Future<int> pickAndImport() async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = '.pbr'
    ..multiple = true;
  final picked = Completer<void>();
  input.onchange = ((web.Event _) => picked.complete()).toJS;
  input.click();
  await picked.future;
  final files = input.files;
  if (files == null) return 0;
  var n = 0;
  for (var i = 0; i < files.length; i++) {
    final f = files.item(i)!;
    final data = (await f.arrayBuffer().toDart).toDart.asUint8List();
    try {
      final h = RecordingData.readHeader(data);
      final id = f.name.replaceAll(Pbr.ext, '');
      await _putChunk(id, 0, data);
      await _putMeta(id, {'file': f.name, 'header': h.toJson(), 'bytes': data.length});
      n++;
    } catch (_) {
      /* not a recording */
    }
  }
  return n;
}
