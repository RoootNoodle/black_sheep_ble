import 'errors.dart';
import 'transport/ble_transport.dart';

/// Turns any error from a transport call into a public [BlackSheepException].
BlackSheepException mapTransportError(Object error, String operation) {
  if (error is BlackSheepException) return error;
  if (error is! BleTransportException) {
    return ScannerOperationException(operation, 'Unexpected error: $error',
        cause: error);
  }
  return switch (error.kind) {
    BleTransportError.disconnected => NotConnectedException(
        '$operation failed: the scanner is not connected',
        cause: error),
    BleTransportError.unavailable =>
      BluetoothUnavailableException(error.message, cause: error),
    BleTransportError.permission =>
      BlePermissionException(error.message, cause: error),
    BleTransportError.notFound => UnsupportedScannerException(
        '$operation failed: ${error.message}. Is this a Black Sheep scanner with current firmware?',
        cause: error,
      ),
    BleTransportError.timeout ||
    BleTransportError.notSupported ||
    BleTransportError.gatt ||
    BleTransportError.other =>
      ScannerOperationException(
        operation,
        error.message,
        attErrorCode: error.attErrorCode,
        cause: error,
      ),
  };
}
