import 'dart:typed_data';

/// The scanner's fixed 16-byte factory identity from `SCANNER_ID`.
///
/// Treat it as opaque. [toString] gives a UUID-style hex string (no byte
/// swapping), which is how MIOT apps store it.
class ScannerId {
  ScannerId._(this._bytes);

  /// Wraps a 16-byte value. Throws [FormatException] on a wrong length.
  factory ScannerId.fromBytes(List<int> bytes) {
    if (bytes.length != 16) {
      throw FormatException('SCANNER_ID must be 16 bytes, got ${bytes.length}');
    }
    return ScannerId._(Uint8List.fromList(bytes));
  }

  final Uint8List _bytes;

  /// A copy of the raw 16 bytes.
  Uint8List get bytes => Uint8List.fromList(_bytes);

  /// True when the eFuse ID was blank and the scanner used its Bluetooth MAC
  /// (bytes 0–9 zero, bytes 10–15 the MAC).
  bool get isMacFallback =>
      _bytes.take(10).every((b) => b == 0) &&
      _bytes.skip(10).any((b) => b != 0);

  /// Lower-case hex without dashes (32 characters).
  String toHex() =>
      _bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  @override
  String toString() {
    final h = toHex();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  @override
  bool operator ==(Object other) =>
      other is ScannerId && other.toHex() == toHex();

  @override
  int get hashCode => toHex().hashCode;
}
