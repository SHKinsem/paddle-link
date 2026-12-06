/// Phone-side link to the paddle Hall boards (SHKinsem/xiao-nrf52840-firmware
/// paddle_bench and paddle_node): decode the sample stream into raw samples
/// and physical-unit readings, compute calibrated outputs, read/write the
/// console parameters and the calibration, keep phone-side recordings (PBR1)
/// and export them as CSV. No UI. The BLE side is in paddle_link_ble.dart
/// ([PaddleLink] to scan and connect); debug screens are in the separate
/// paddle_link_debug package.
library;

export 'src/util.dart' show SerialQueue, SequenceTracker, WrappingSequenceTracker;

export 'src/protocol.dart';
export 'src/config.dart';
export 'src/console.dart';
export 'src/hub.dart';
export 'src/live.dart';
export 'src/node.dart';
export 'src/reading.dart';
export 'src/recording.dart';
export 'src/session.dart';
export 'src/shake.dart';
export 'src/signal.dart';
export 'src/transport.dart';
