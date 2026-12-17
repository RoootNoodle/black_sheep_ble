import 'protocol/tag_record.dart';

/// Base class of every exception this package throws for BLE or scanner
/// failures. Bad arguments throw [ArgumentError] instead.
abstract class BlackSheepException implements Exception {
  const BlackSheepException(this.message, {this.cause});

  final String message;

  /// The underlying error, if any (e.g. from the BLE library).
  final Object? cause;

  @override
  String toString() => '$runtimeType: $message';
}

/// Bluetooth is off, unsupported, or not available on this device.
class BluetoothUnavailableException extends BlackSheepException {
  const BluetoothUnavailableException(super.message, {super.cause});
}

/// The app lacks Bluetooth permission, or the user denied it.
class BlePermissionException extends BlackSheepException {
  const BlePermissionException(super.message, {super.cause});
}

/// Opening the link to the scanner failed.
class ScannerConnectionException extends BlackSheepException {
  const ScannerConnectionException(super.message, {super.cause});
}

/// The scanner is not connected (closed, reconnecting, or the link dropped
/// during the operation).
class NotConnectedException extends BlackSheepException {
  const NotConnectedException(super.message, {super.cause});
}

/// The device is not a Black Sheep scanner, or its firmware lacks a needed
/// characteristic.
class UnsupportedScannerException extends BlackSheepException {
  const UnsupportedScannerException(super.message, {super.cause});
}

/// The scanner is busy: a download is already running (from this app or an
/// abandoned earlier one), or a firmware update is in progress.
class ScannerBusyException extends BlackSheepException {
  const ScannerBusyException(super.message, {super.cause});
}

/// A read, write or subscribe failed or timed out.
class ScannerOperationException extends BlackSheepException {
  const ScannerOperationException(
    this.operation,
    super.message, {
    this.attErrorCode,
    super.cause,
  });

  /// What was being done, e.g. `read TAG_COUNT`.
  final String operation;

  /// ATT error code from the scanner, when the platform reports it
  /// (`0x0D` bad length, `0x0E` internal/busy, `0x13` value not allowed).
  final int? attErrorCode;

  @override
  String toString() {
    final att = attErrorCode == null
        ? ''
        : ' (ATT 0x${attErrorCode!.toRadixString(16).padLeft(2, '0')})';
    return 'ScannerOperationException: $operation: $message$att';
  }
}

/// A download stopped before the expected number of records arrived.
///
/// The scanner sends no end-of-download marker, so the package compares
/// against `TAG_COUNT` and gives up after [ConnectOptions.downloadIdleTimeout]
/// of silence.
class DownloadIncompleteException extends BlackSheepException {
  DownloadIncompleteException({
    required this.expected,
    required this.received,
    this.records = const [],
  }) : super(
            'Received $received of $expected records before the scanner went quiet');

  final int expected;

  /// Records received ([BlackSheepScanner.downloadTags]) or saved and
  /// acknowledged ([BlackSheepScanner.syncTags]) before it stopped.
  final int received;

  /// The partial records from [BlackSheepScanner.downloadTags]; empty for
  /// [BlackSheepScanner.syncTags].
  final List<TagRecord> records;
}
