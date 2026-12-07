import 'dart:typed_data';

/// The scanner's clock: seconds since 2026-01-01 00:00:00 UTC (the MIOT epoch),
/// stored as a little-endian `uint32`.
///
/// See doc/protocol.md, "Clock".
abstract final class MiotClock {
  /// 2026-01-01 00:00:00 UTC as Unix seconds.
  static const epochUnixSeconds = 1767225600;

  /// Largest value the scanner can hold (2162-02-07 06:28:15 UTC).
  static const maxSeconds = 0xFFFFFFFF;

  static final DateTime epoch = DateTime.utc(2026);

  /// Converts [time] to MIOT seconds, dropping sub-second precision.
  ///
  /// Throws [ArgumentError] if [time] is before 2026-01-01 UTC or after the
  /// `uint32` range.
  static int toMiotSeconds(DateTime time) {
    final unix = time.toUtc().millisecondsSinceEpoch ~/ 1000;
    final seconds = unix - epochUnixSeconds;
    if (seconds < 0 || seconds > maxSeconds) {
      throw ArgumentError.value(
        time,
        'time',
        'Outside the scanner clock range (2026-01-01 to 2162-02-07 UTC)',
      );
    }
    return seconds;
  }

  /// Converts MIOT seconds to a UTC [DateTime].
  static DateTime toDateTime(int miotSeconds) =>
      DateTime.fromMillisecondsSinceEpoch(
        (epochUnixSeconds + miotSeconds) * 1000,
        isUtc: true,
      );

  /// Encodes MIOT seconds as the 4-byte `SET_CLOCK` payload.
  static Uint8List encode(int miotSeconds) {
    if (miotSeconds < 0 || miotSeconds > maxSeconds) {
      throw RangeError.range(miotSeconds, 0, maxSeconds, 'miotSeconds');
    }
    return (ByteData(4)..setUint32(0, miotSeconds, Endian.little))
        .buffer
        .asUint8List();
  }

  /// Decodes a 4-byte `SET_CLOCK` value. Throws [FormatException] on a wrong length.
  static int decode(List<int> bytes) {
    if (bytes.length != 4) {
      throw FormatException('Clock value must be 4 bytes, got ${bytes.length}');
    }
    return ByteData.sublistView(Uint8List.fromList(bytes))
        .getUint32(0, Endian.little);
  }
}
