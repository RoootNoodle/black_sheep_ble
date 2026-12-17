import 'dart:typed_data';

import 'tag_record.dart';

/// Stored scan counts from `TAG_COUNT` (3 × little-endian `uint32`).
class TagCounts {
  const TagCounts(
      {required this.all, required this.unsynced, required this.synced});

  /// Decodes the 12-byte value. Throws [FormatException] on a wrong length.
  factory TagCounts.fromBytes(List<int> bytes) {
    if (bytes.length != 12) {
      throw FormatException('TAG_COUNT must be 12 bytes, got ${bytes.length}');
    }
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    return TagCounts(
      all: data.getUint32(0, Endian.little),
      unsynced: data.getUint32(4, Endian.little),
      synced: data.getUint32(8, Endian.little),
    );
  }

  final int all;
  final int unsynced;
  final int synced;

  /// The count matching [filter].
  int of(TagFilter filter) => switch (filter) {
        TagFilter.all => all,
        TagFilter.unsynced => unsynced,
        TagFilter.synced => synced,
      };

  @override
  bool operator ==(Object other) =>
      other is TagCounts &&
      other.all == all &&
      other.unsynced == unsynced &&
      other.synced == synced;

  @override
  int get hashCode => Object.hash(all, unsynced, synced);

  @override
  String toString() =>
      'TagCounts(all: $all, unsynced: $unsynced, synced: $synced)';
}
