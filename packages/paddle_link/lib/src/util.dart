// SerialQueue and the sequence trackers, copied from watch-link link_core so this
// package stands alone.
import 'dart:async';

/// Runs asynchronous actions strictly one after another, in call order.
///
/// Both receivers talk to devices that answer one command at a time. A
/// failed action fails only its own future; the queue keeps going.
final class SerialQueue {
  Future<void> _tail = Future.value();

  /// Schedules [action] after every action queued before it.
  Future<T> run<T>(FutureOr<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Completes once everything queued so far has finished.
  Future<void> get idle => _tail;
}

/// Tracks an increasing counter (packet sequence numbers, or sample index
/// ranges) and accounts for what went missing. It never fills gaps.
///
/// Call [classify] to look at an incoming value without recording it, then
/// [accept] once the item is actually taken. That split lets a receiver
/// reject an item for other reasons without disturbing the counters.
final class SequenceTracker {
  int? _next;

  /// Total count skipped over by accepted items.
  int missing = 0;

  /// The value the next in-order item should carry, or null before the first.
  int? get expected => _next;

  /// 0 when [first] is in order (or the first item), a positive number of
  /// skipped values when it jumps ahead, or a negative distance when it is
  /// behind (a duplicate or a stale item).
  int classify(int first) => _next == null ? 0 : first - _next!;

  /// Records an item covering `[first, first + count)`. A forward jump is
  /// added to [missing]; the tracker then expects `first + count`.
  void accept(int first, [int count = 1]) {
    final d = classify(first);
    if (d > 0) missing += d;
    _next = first + count;
  }

  /// Forgets the position (e.g. a new device session); keeps [missing].
  void restart() => _next = null;

  /// Forgets everything.
  void reset() {
    _next = null;
    missing = 0;
  }
}

/// Counts lost items from a per-item counter that wraps at [modulus] (e.g.
/// a u16 sample counter). A jump back to 0, or any jump of half the range
/// or more, is the device restarting its counter (not a loss) and is counted
/// in [restarts]. It never fills gaps.
final class WrappingSequenceTracker {
  final int modulus;
  int? _next;
  int missing = 0, restarts = 0;
  WrappingSequenceTracker({this.modulus = 0x10000});

  /// Records [value]; returns how many items were skipped before it.
  int accept(int value) {
    final next = _next;
    var lost = 0;
    if (next != null && value != next) {
      final d = (value - next) % modulus;
      if (value == 0 || d >= modulus ~/ 2) {
        restarts++;
      } else {
        lost = d;
        missing += d;
      }
    }
    _next = (value + 1) % modulus;
    return lost;
  }

  /// Forgets the position (e.g. after a parameter change); keeps counts.
  void restart() => _next = null;

  void reset() {
    _next = null;
    missing = 0;
    restarts = 0;
  }
}
