/// Bluetooth LE client for the MIOT Black Sheep RFID scanner.
///
/// Start with [BlackSheepBle]. See the README for a walkthrough.
library;

export 'src/black_sheep_ble.dart' show BlackSheepBle;
export 'src/black_sheep_scanner.dart' show BlackSheepScanner;
export 'src/errors.dart';
export 'src/models.dart';
export 'src/protocol/miot_clock.dart' show MiotClock;
export 'src/protocol/scanner_id.dart' show ScannerId;
export 'src/protocol/scanner_name.dart' show ScannerName;
export 'src/protocol/tag_counts.dart' show TagCounts;
export 'src/protocol/tag_record.dart' show TagFilter, TagRecord, TagType;
export 'src/protocol/uuids.dart' show BlackSheepUuids;
export 'src/transport/ble_transport.dart';
export 'src/transport/universal_ble_transport.dart' show UniversalBleTransport;
