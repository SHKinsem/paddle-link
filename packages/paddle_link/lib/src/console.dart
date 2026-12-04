import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'util.dart';
import 'config.dart';
import 'transport.dart';

final class PaddleCommandException implements Exception {
  final String command, reply;
  const PaddleCommandException(this.command, this.reply);
  @override
  String toString() => '$command: $reply';
}

/// Line console over the BLE UART. paddle_bench answers each command with
/// `ok` or `error: try help`, except `status` (ends with its `stats` line)
/// and `help`. Commands are strictly serialized.
final class PaddleConsole {
  final PaddleTransport transport;
  final Duration timeout;
  final _lines = StreamController<String>.broadcast(sync: true);
  final _decoder = const Utf8Decoder(allowMalformed: true);
  final _queue = SerialQueue();
  StreamSubscription<Uint8List>? _sub;
  String _partial = '';

  PaddleConsole(this.transport, {this.timeout = const Duration(seconds: 5)}) {
    _sub = transport.console.listen(_feed);
  }

  /// Every complete line from the board.
  Stream<String> get lines => _lines.stream;

  void _feed(Uint8List data) {
    _partial += _decoder.convert(data);
    while (true) {
      final i = _partial.indexOf('\n');
      if (i < 0) break;
      final line = _partial.substring(0, i).trim();
      _partial = _partial.substring(i + 1);
      if (line.isNotEmpty && !_lines.isClosed) _lines.add(line);
    }
    if (_partial.length > 4096) _partial = '';
  }

  /// Sends [command]; completes with the lines up to and including the line
  /// accepted by [until] (default `ok`). Throws on `error...` or timeout.
  Future<List<String>> ask(String command, {bool Function(String)? until, Duration? timeout}) =>
      _queue.run(() => _ask(command, until ?? (l) => l == 'ok', timeout ?? this.timeout));

  Future<List<String>> _ask(String command, bool Function(String) until, Duration limit) async {
    final got = <String>[];
    final done = Completer<void>();
    final sub = lines.listen((l) {
      if (done.isCompleted) return;
      got.add(l);
      if (l.startsWith('error')) {
        done.completeError(PaddleCommandException(command, l));
      } else if (until(l)) {
        done.complete();
      }
    });
    try {
      await transport.writeConsole(Uint8List.fromList(utf8.encode('$command\n')));
      await done.future.timeout(limit);
      return got;
    } on TimeoutException {
      throw PaddleCommandException(command, '${limit.inSeconds} 秒内没有回复');
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Reads the configuration back with `status`.
  Future<PaddleConfig> status() async =>
      PaddleConfig.parseStatus(await ask('status', until: (l) => l.startsWith('stats ')));

  /// The raw `status` lines (cfg, pwr, rng, hal2, node, cal, stats …).
  Future<List<String>> statusLines() => ask('status', until: (l) => l.startsWith('stats '));

  Future<void> close() async {
    await _sub?.cancel();
    await _lines.close();
  }
}
