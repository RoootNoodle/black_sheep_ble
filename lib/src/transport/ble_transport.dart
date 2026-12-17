import 'dart:typed_data';

import '../models.dart';

/// Kind of failure reported by a [BleTransport].
enum BleTransportError {
  disconnected,
  timeout,
  unavailable,
  permission,
  notSupported,
  notFound,
  gatt,
  other
}

/// Error thrown by every [BleTransport] method.
class BleTransportException implements Exception {
  const BleTransportException(this.kind, this.message,
      {this.attErrorCode, this.cause});

  final BleTransportError kind;
  final String message;

  /// ATT error code from the peripheral, if the platform exposes it.
  final int? attErrorCode;
  final Object? cause;

  @override
  String toString() => 'BleTransportException(${kind.name}): $message';
}

/// One advertisement seen during a scan.
class ScanAdvert {
  const ScanAdvert({required this.deviceId, this.name, this.rssi});

  final String deviceId;
  final String? name;
  final int? rssi;
}

/// The minimal BLE central operations the package needs.
///
/// [UniversalBleTransport] is the default. Implement this to use another BLE
/// library, or a fake in tests. Every method throws [BleTransportException]
/// on failure. UUIDs are full 128-bit, lower-case strings.
abstract interface class BleTransport {
  Stream<BluetoothState> get adapterState;

  Future<BluetoothState> getAdapterState();

  Future<bool> hasPermissions();

  Future<void> requestPermissions();

  /// Scans for devices advertising [serviceUuid]. Scanning starts when the
  /// stream is listened to and stops when the subscription is cancelled.
  Stream<ScanAdvert> scan(String serviceUuid);

  /// Shows the platform's device chooser (web), filtered by [serviceUuid].
  Future<ScanAdvert> pickDevice(String serviceUuid);

  /// Opens the link. Completes once connected and ready for GATT operations.
  Future<void> connect(String deviceId, {required Duration timeout});

  /// Closes the link. Never throws.
  Future<void> disconnect(String deviceId);

  /// Emits `true` / `false` as the link to [deviceId] goes up or down.
  Stream<bool> connectionChanges(String deviceId);

  /// Discovers services and returns the characteristic UUIDs of [serviceUuid].
  /// Throws with [BleTransportError.notFound] if the service is absent.
  Future<Set<String>> discoverCharacteristics(
    String deviceId,
    String serviceUuid, {
    required Duration timeout,
  });

  Future<Uint8List> read(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required Duration timeout,
  });

  /// Write with response, so the peripheral's rejections are reported.
  Future<void> write(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    required Duration timeout,
  });

  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    bool enabled, {
    required Duration timeout,
  });

  /// Notification values of one characteristic. Can be listened to before
  /// connecting; values arrive once [setNotify] has enabled them.
  Stream<Uint8List> notifications(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  );
}
