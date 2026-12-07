import 'dart:typed_data';

/// Rules for the advertised scanner name (`SCANNER_NAME`).
abstract final class ScannerName {
  static const defaultName = 'MIOT-Black-Sheep';

  /// Longest name that fits in the advertising packet.
  static const maxLength = 26;

  /// Checks [name] and returns its bytes.
  ///
  /// Throws [ArgumentError] unless [name] is 1–26 printable ASCII characters
  /// (0x20–0x7E).
  // REVIEW: Rejects up front instead of letting the firmware silently truncate or replace bytes with '?'.
  static Uint8List encode(String name) {
    if (name.isEmpty || name.length > maxLength) {
      throw ArgumentError.value(name, 'name', 'Must be 1–$maxLength characters');
    }
    final units = name.codeUnits;
    if (units.any((c) => c < 0x20 || c > 0x7E)) {
      throw ArgumentError.value(name, 'name', 'Must be printable ASCII only');
    }
    return Uint8List.fromList(units);
  }

  /// Decodes the bytes read from the scanner.
  static String decode(List<int> bytes) => String.fromCharCodes(bytes);
}
