import 'dart:typed_data';
import 'protocol.dart';

/// Ring buffer of the most recent samples for live plotting.
final class LiveBuffer {
  final int capacity;
  final Float64List _t;
  final Int16List _raw; // sample-major: [i * 12 + c]
  final Uint8List _flags;
  final Int16List _temp;
  int _head = 0, _count = 0;
  final _unwrap = TimeUnwrapper();
  int? _t0;

  LiveBuffer(this.capacity)
    : _t = Float64List(capacity),
      _raw = Int16List(capacity * 12),
      _flags = Uint8List(capacity),
      _temp = Int16List(capacity);

  int get length => _count;

  /// Board time of the newest sample, seconds since the buffer started.
  double get latestT => _count == 0 ? 0 : _t[(_head - 1 + capacity) % capacity];

  void add(PaddleSample s) {
    final us = _unwrap.unwrap(s.tUs);
    _t0 ??= us;
    var t = (us - _t0!) / 1e6;
    // The board's clock restarts when switching timing mode; keep time monotonic.
    if (_count > 0 && t < latestT) {
      _t0 = us - (latestT * 1e6).round();
      t = latestT;
    }
    _t[_head] = t;
    _raw.setRange(_head * 12, _head * 12 + 12, s.raw);
    _flags[_head] = s.flags;
    _temp[_head] = s.tempRaw;
    _head = (_head + 1) % capacity;
    if (_count < capacity) _count++;
  }

  int _idx(int i) => (_head - _count + i + capacity) % capacity;

  /// i = 0 is the oldest kept sample.
  double t(int i) => _t[_idx(i)];
  int raw(int i, int channel) => _raw[_idx(i) * 12 + channel];
  int flags(int i) => _flags[_idx(i)];

  /// Chip temperature of sample [i] in °C, if the board sent it.
  double? tempC(int i) => flags(i) & 0x80 != 0 ? PaddleSample.hallTempC(_temp[_idx(i)]) : null;

  bool has(int i, int channel) => PaddleSample.flagsHave(flags(i), channel);

  /// Index of the first sample with t >= [time] (binary search).
  int lowerBound(double time) {
    var lo = 0, hi = _count;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (t(m) < time) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo;
  }

  void clear() {
    _head = 0;
    _count = 0;
    _t0 = null;
    _unwrap.reset();
  }
}
