import 'dart:typed_data';

import 'package:black_sheep_ble/black_sheep_ble.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List hex(String s) => Uint8List.fromList([
      for (final b in s.split(' ')) int.parse(b, radix: 16),
    ]);

void main() {
  group('TagRecord', () {
    // Worked example from the firmware's components/ble_manager/README.md §6.1.
    final example = hex('08 b5 60 00 15 2d 87 b8 1f 7d 03 00 00 01');

    test('decodes the documented example', () {
      final r = TagRecord.fromBytes(example);
      expect(r.timestamp, 6337800);
      expect(r.scannedAt, DateTime.utc(2026, 3, 15, 8, 30));
      expect(r.tagId, BigInt.from(982000123456789));
      expect(r.tagIdString, '982000123456789');
      expect(r.sent, isFalse);
      expect(r.type, TagType.rfid);
    });

    test('encodes back to the same bytes', () {
      expect(TagRecord.fromBytes(example).toBytes(), example);
    });

    test('handles tag IDs above 2^63 without going negative', () {
      final bytes = hex('00 00 00 00 ff ff ff ff ff ff ff ff 01 00');
      final r = TagRecord.fromBytes(bytes);
      expect(r.tagIdString, '18446744073709551615');
      expect(r.sent, isTrue);
      expect(r.type, TagType.unknown);
      expect(r.toBytes(), bytes);
    });

    test('pads short IDs to 15 digits', () {
      final r = TagRecord(timestamp: 0, tagId: BigInt.from(123));
      expect(r.tagIdPadded, '000000000000123');
    });

    test('rejects wrong lengths and out-of-range values', () {
      expect(() => TagRecord.fromBytes(Uint8List(12)), throwsFormatException);
      expect(
          () => TagRecord(timestamp: -1, tagId: BigInt.zero), throwsRangeError);
      expect(() => TagRecord(timestamp: 0, tagId: BigInt.one << 64),
          throwsArgumentError);
    });

    test('isSameScan ignores sent and type', () {
      final a = TagRecord(timestamp: 5, tagId: BigInt.two, typeCode: 1);
      expect(a.isSameScan(a.copyWith(sent: true, typeCode: 0)), isTrue);
      expect(a.isSameScan(a.copyWith(timestamp: 6)), isFalse);
    });
  });

  test('TagCounts decodes the documented example', () {
    final c = TagCounts.fromBytes(hex('78 00 00 00 14 00 00 00 64 00 00 00'));
    expect(c, const TagCounts(all: 120, unsynced: 20, synced: 100));
    expect(c.of(TagFilter.unsynced), 20);
    expect(() => TagCounts.fromBytes(Uint8List(11)), throwsFormatException);
  });

  group('MiotClock', () {
    test('converts the documented example', () {
      final s = MiotClock.toMiotSeconds(DateTime.utc(2026, 3, 15, 8, 30));
      expect(s, 6337800);
      expect(MiotClock.encode(s), hex('08 b5 60 00'));
      expect(MiotClock.decode(hex('08 b5 60 00')), 6337800);
    });

    test('works with local times', () {
      final utc = DateTime.utc(2026, 6, 1, 12);
      expect(
          MiotClock.toMiotSeconds(utc.toLocal()), MiotClock.toMiotSeconds(utc));
    });

    test('rejects times outside the uint32 range', () {
      expect(
          () => MiotClock.toMiotSeconds(DateTime.utc(2025, 12, 31, 23, 59, 59)),
          throwsArgumentError);
      expect(() => MiotClock.toMiotSeconds(DateTime.utc(2163)),
          throwsArgumentError);
      expect(MiotClock.toMiotSeconds(DateTime.utc(2026)), 0);
    });
  });

  test('ScannerId formats like the MIOT apps and detects the MAC fallback', () {
    final id = ScannerId.fromBytes(
        hex('00 00 00 00 00 00 00 00 00 00 aa bb cc dd ee ff'));
    expect(id.toString(), '00000000-0000-0000-0000-aabbccddeeff');
    expect(id.isMacFallback, isTrue);
    expect(ScannerId.fromBytes(List.filled(16, 1)).isMacFallback, isFalse);
    expect(() => ScannerId.fromBytes(Uint8List(15)), throwsFormatException);
  });

  group('ScannerName', () {
    test('accepts 1–26 printable ASCII characters', () {
      expect(ScannerName.encode('Gate-2'), 'Gate-2'.codeUnits);
      expect(ScannerName.encode('A' * 26).length, 26);
    });

    test('rejects empty, too long and non-ASCII names', () {
      expect(() => ScannerName.encode(''), throwsArgumentError);
      expect(() => ScannerName.encode('A' * 27), throwsArgumentError);
      expect(() => ScannerName.encode('Één'), throwsArgumentError);
      expect(() => ScannerName.encode('tab\there'), throwsArgumentError);
    });
  });
}
