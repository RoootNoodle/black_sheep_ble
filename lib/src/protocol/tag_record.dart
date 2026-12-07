import 'dart:typed_data';

import 'miot_clock.dart';

/// Where a scan came from, as reported by the scanner.
enum TagType {
  unknown,

  /// Read by the RFID reader.
  rfid,

  /// Produced by the firmware's simulator.
  simulator,
}

/// Which stored scans to download.
enum TagFilter {
  all,

  /// Not yet acknowledged by a phone.
  unsynced,

  /// Already acknowledged by a phone.
  synced,
}

/// One scan, as sent on `TAG_EVENT` / `TAG_DATA` (14 bytes, little-endian).
///
/// A scan is identified by [tagId] + [timestamp]; that pair is what
/// acknowledging and deleting match on. See doc/protocol.md, "Tag record".
class TagRecord {
  TagRecord({
    required this.timestamp,
    required this.tagId,
    this.sent = false,
    this.typeCode = 0,
  }) {
    if (timestamp < 0 || timestamp > MiotClock.maxSeconds) {
      throw RangeError.range(timestamp, 0, MiotClock.maxSeconds, 'timestamp');
    }
    if (tagId.isNegative || tagId > _maxUint64) {
      throw ArgumentError.value(tagId, 'tagId', 'Must fit in an unsigned 64-bit integer');
    }
    if (typeCode < 0 || typeCode > 0xFF) {
      throw RangeError.range(typeCode, 0, 0xFF, 'typeCode');
    }
  }

  static const byteLength = 14;
  static final _maxUint64 = (BigInt.one << 64) - BigInt.one;
  static final _mask32 = BigInt.from(0xFFFFFFFF);

  /// Decodes a 14-byte record. Throws [FormatException] on a wrong length.
  factory TagRecord.fromBytes(List<int> bytes) {
    if (bytes.length != byteLength) {
      throw FormatException(
          'Tag record must be $byteLength bytes, got ${bytes.length}');
    }
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    // REVIEW: uint64 read as two uint32 halves into a BigInt; ByteData.getUint64 throws on web and Dart ints lose precision there.
    final low = data.getUint32(4, Endian.little);
    final high = data.getUint32(8, Endian.little);
    return TagRecord(
      timestamp: data.getUint32(0, Endian.little),
      tagId: (BigInt.from(high) << 32) | BigInt.from(low),
      sent: data.getUint8(12) != 0,
      typeCode: data.getUint8(13),
    );
  }

  /// Seconds since 2026-01-01 00:00:00 UTC, as stored on the scanner.
  final int timestamp;

  /// The RFID tag number (unsigned 64-bit).
  final BigInt tagId;

  /// Whether a phone has acknowledged this scan. Live events are always `false`.
  final bool sent;

  /// Raw type byte; see [type]. Records from a download always have 0.
  final int typeCode;

  TagType get type => switch (typeCode) {
        1 => TagType.rfid,
        2 => TagType.simulator,
        _ => TagType.unknown,
      };

  /// When the scan was taken, in UTC.
  DateTime get scannedAt => MiotClock.toDateTime(timestamp);

  /// [tagId] in decimal, without padding.
  String get tagIdString => tagId.toString();

  /// [tagId] in decimal, zero-padded to the 15 digits of an ISO 11784 number.
  String get tagIdPadded => tagIdString.padLeft(15, '0');

  /// Encodes the record as the 14 bytes the scanner expects.
  Uint8List toBytes() {
    final data = ByteData(byteLength)
      ..setUint32(0, timestamp, Endian.little)
      ..setUint32(4, (tagId & _mask32).toInt(), Endian.little)
      ..setUint32(8, (tagId >> 32).toInt(), Endian.little)
      ..setUint8(12, sent ? 1 : 0)
      ..setUint8(13, typeCode);
    return data.buffer.asUint8List();
  }

  /// Whether [other] is the same scan (same [tagId] and [timestamp]).
  bool isSameScan(TagRecord other) =>
      timestamp == other.timestamp && tagId == other.tagId;

  TagRecord copyWith({int? timestamp, BigInt? tagId, bool? sent, int? typeCode}) =>
      TagRecord(
        timestamp: timestamp ?? this.timestamp,
        tagId: tagId ?? this.tagId,
        sent: sent ?? this.sent,
        typeCode: typeCode ?? this.typeCode,
      );

  @override
  bool operator ==(Object other) =>
      other is TagRecord &&
      other.timestamp == timestamp &&
      other.tagId == tagId &&
      other.sent == sent &&
      other.typeCode == typeCode;

  @override
  int get hashCode => Object.hash(timestamp, tagId, sent, typeCode);

  @override
  String toString() =>
      'TagRecord(tag: $tagIdString, at: ${scannedAt.toIso8601String()}, '
      'sent: $sent, type: ${type.name})';
}
