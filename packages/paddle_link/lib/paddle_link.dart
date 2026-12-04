/// Phone-side receiver for the paddle Hall board bench firmware
/// (SHKinsem/xiao-nrf52840-firmware source/paddle_bench): decode the 29-byte
/// sample stream, read/write the console parameters, keep phone-side
/// recordings (PBR1 files) and export them as CSV. Pure Dart; the BLE adapter
/// lives in paddle_link_ble.dart.
library;

export 'package:link_core/link_core.dart' show SerialQueue, SequenceTracker, WrappingSequenceTracker;

export 'src/protocol.dart';
export 'src/config.dart';
export 'src/console.dart';
export 'src/live.dart';
export 'src/recording.dart';
export 'src/session.dart';
export 'src/signal.dart';
export 'src/transport.dart';
