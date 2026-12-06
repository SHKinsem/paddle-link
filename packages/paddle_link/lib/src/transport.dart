import 'dart:typed_data';

/// GATT identities of paddle_bench (all on the Nordic UART base UUID).
abstract final class PaddleGatt {
  static const namePrefix = 'PADDLE';
  static const service = '6e5a0001-b5a3-f393-e0a9-e50e24dcca9e';
  static const data = '6e5a0002-b5a3-f393-e0a9-e50e24dcca9e'; // notify: samples
  static const ctrl = '6e5a0003-b5a3-f393-e0a9-e50e24dcca9e'; // write: u16 rate, u16 spi kHz
  static const stats = '6e5a0004-b5a3-f393-e0a9-e50e24dcca9e'; // read: 52 bytes
  static const nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e'; // phone -> board
  static const nusTx = '6e400003-b5a3-f393-e0a9-e50e24dcca9e'; // board -> phone
}

/// The link to one connected board. The BLE implementation subscribes to the
/// console TX and data characteristics; tests use a fake.
abstract interface class PaddleTransport {
  /// Console bytes from the board (NUS TX notifications), in order.
  Stream<Uint8List> get console;

  /// DATA notifications (sample batches).
  Stream<Uint8List> get data;

  Future<void> writeConsole(Uint8List bytes);
  Future<Uint8List> readStats();

  /// Fires once when the link is lost.
  Future<void> get disconnected;
  Future<void> close();
}

/// A transport that also carries what a hub board forwards from other boards
/// (paddle_node 0.5+ `role hub`, characteristic 6e5a0005). Empty when the
/// board has no such characteristic.
abstract interface class PaddleHubTransport implements PaddleTransport {
  /// Hub notifications (see HubPacket).
  Stream<Uint8List> get remote;
}
