import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:black_sheep_ble/black_sheep_ble.dart';

typedef Write = ({String characteristic, List<int> value});

/// In-memory Black Sheep scanner that behaves like firmware 1.0.x over BLE.
class FakeTransport implements BleTransport {
  static const deviceId = 'aa:bb:cc:dd:ee:ff';
  static const allCharacteristics = {
    BlackSheepUuids.tagEvent,
    BlackSheepUuids.getAllTags,
    BlackSheepUuids.getUnsyncedTags,
    BlackSheepUuids.tagData,
    BlackSheepUuids.tagCount,
    BlackSheepUuids.tagSyncAck,
    BlackSheepUuids.getSyncedTags,
    BlackSheepUuids.deleteTag,
    BlackSheepUuids.deleteAllTags,
    BlackSheepUuids.setClock,
    BlackSheepUuids.scannerName,
    BlackSheepUuids.scannerId,
    BlackSheepUuids.factoryReset,
    BlackSheepUuids.firmwareVersion,
  };

  // Device state.
  List<TagRecord> stored = [];
  Uint8List clock = Uint8List(4);
  String name = ScannerName.defaultName;
  List<int> idBytes = [
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0xaa,
    0xbb,
    0xcc,
    0xdd,
    0xee,
    0xff
  ];
  String firmwareVersion = '1.0.1';
  Set<String> characteristics = {...allCharacteristics};
  bool hasService = true;

  // Behaviour switches.
  int failNextConnects = 0;
  bool rejectNextTrigger = false;

  /// Stop a dump after this many records (simulates a silent failure).
  int? dumpStopAfter;

  // Observations.
  final writes = <Write>[];
  final notifyEnabled = <String>{};
  int connectCalls = 0;
  bool connected = false;

  final _link = StreamController<bool>.broadcast();
  final _values = <String, StreamController<Uint8List>>{};

  StreamController<Uint8List> _ctrl(String c) =>
      _values.putIfAbsent(c, StreamController<Uint8List>.broadcast);

  List<List<int>> writesTo(String characteristic) => [
        for (final w in writes)
          if (w.characteristic == characteristic) w.value
      ];

  /// The scanner disappears (out of range, battery).
  void dropLink() {
    connected = false;
    notifyEnabled.clear();
    _link.add(false);
  }

  /// A tag is scanned on the device.
  void scanTag(TagRecord record) {
    stored.add(record);
    if (connected && notifyEnabled.contains(BlackSheepUuids.tagEvent)) {
      _ctrl(BlackSheepUuids.tagEvent).add(record.toBytes());
    }
  }

  void _requireConnected() {
    if (!connected) {
      throw const BleTransportException(
          BleTransportError.disconnected, 'not connected');
    }
  }

  Never _att(int code) =>
      throw BleTransportException(BleTransportError.gatt, 'ATT error',
          attErrorCode: code);

  @override
  Stream<BluetoothState> get adapterState =>
      Stream.value(BluetoothState.poweredOn);

  @override
  Future<BluetoothState> getAdapterState() async => BluetoothState.poweredOn;

  @override
  Future<bool> hasPermissions() async => true;

  @override
  Future<void> requestPermissions() async {}

  @override
  Stream<ScanAdvert> scan(String serviceUuid) => Stream.fromIterable([
        ScanAdvert(deviceId: deviceId, name: name, rssi: -60),
      ]);

  @override
  Future<ScanAdvert> pickDevice(String serviceUuid) async =>
      ScanAdvert(deviceId: deviceId, name: name);

  @override
  Future<void> connect(String deviceId, {required Duration timeout}) async {
    connectCalls++;
    await Future<void>.delayed(Duration.zero);
    if (failNextConnects > 0) {
      failNextConnects--;
      throw const BleTransportException(BleTransportError.gatt, 'GATT 133');
    }
    connected = true;
    _link.add(true);
  }

  @override
  Future<void> disconnect(String deviceId) async {
    if (!connected) return;
    connected = false;
    notifyEnabled.clear();
    _link.add(false);
  }

  @override
  Stream<bool> connectionChanges(String deviceId) => _link.stream;

  @override
  Future<Set<String>> discoverCharacteristics(
      String deviceId, String serviceUuid,
      {required Duration timeout}) async {
    _requireConnected();
    if (!hasService) {
      throw const BleTransportException(
          BleTransportError.notFound, 'service not found');
    }
    return characteristics;
  }

  @override
  Future<Uint8List> read(String deviceId, String serviceUuid, String c,
      {required Duration timeout}) async {
    _requireConnected();
    return switch (c) {
      BlackSheepUuids.tagCount => _counts(),
      BlackSheepUuids.setClock => clock,
      BlackSheepUuids.scannerName => Uint8List.fromList(ascii.encode(name)),
      BlackSheepUuids.scannerId => Uint8List.fromList(idBytes),
      BlackSheepUuids.firmwareVersion =>
        Uint8List.fromList(ascii.encode(firmwareVersion)),
      _ => _att(0x02),
    };
  }

  Uint8List _counts() {
    final unsynced = stored.where((r) => !r.sent).length;
    return (ByteData(12)
          ..setUint32(0, stored.length, Endian.little)
          ..setUint32(4, unsynced, Endian.little)
          ..setUint32(8, stored.length - unsynced, Endian.little))
        .buffer
        .asUint8List();
  }

  @override
  Future<void> write(
      String deviceId, String serviceUuid, String c, List<int> value,
      {required Duration timeout}) async {
    _requireConnected();
    writes.add((characteristic: c, value: List.of(value)));
    switch (c) {
      case BlackSheepUuids.setClock:
        if (value.length != 4) _att(0x0D);
        clock = Uint8List.fromList(value);
      case BlackSheepUuids.getAllTags:
        _startDump(value, (_) => true);
      case BlackSheepUuids.getUnsyncedTags:
        _startDump(value, (r) => !r.sent);
      case BlackSheepUuids.getSyncedTags:
        _startDump(value, (r) => r.sent);
      case BlackSheepUuids.tagSyncAck:
        if (value.length != 14) _att(0x0D);
        final key = TagRecord.fromBytes(value);
        final i = stored.lastIndexWhere((r) => !r.sent && r.isSameScan(key));
        if (i >= 0) stored[i] = stored[i].copyWith(sent: true);
      case BlackSheepUuids.deleteTag:
        final key = TagRecord.fromBytes(value);
        final i = stored.lastIndexWhere((r) => r.isSameScan(key));
        if (i >= 0) stored.removeAt(i);
      case BlackSheepUuids.deleteAllTags:
        stored.clear();
      case BlackSheepUuids.scannerName:
        name = value.isEmpty
            ? ScannerName.defaultName
            : String.fromCharCodes(value.take(ScannerName.maxLength));
      case BlackSheepUuids.factoryReset:
        if (ascii.decode(value, allowInvalid: true) != 'delete') _att(0x13);
        stored.clear();
      default:
        _att(0x03);
    }
  }

  void _startDump(List<int> value, bool Function(TagRecord) filter) {
    if (value.isEmpty) _att(0x0D);
    if (rejectNextTrigger) {
      rejectNextTrigger = false;
      _att(0x0E);
    }
    final snapshot = stored.where(filter).toList();
    final limit = dumpStopAfter ?? snapshot.length;
    unawaited(Future(() async {
      for (final r in snapshot.take(limit)) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        if (!connected) return;
        _ctrl(BlackSheepUuids.tagData).add(r.toBytes());
      }
    }));
  }

  @override
  Future<void> setNotify(
      String deviceId, String serviceUuid, String c, bool enabled,
      {required Duration timeout}) async {
    _requireConnected();
    enabled ? notifyEnabled.add(c) : notifyEnabled.remove(c);
  }

  @override
  Stream<Uint8List> notifications(
          String deviceId, String serviceUuid, String c) =>
      _ctrl(c).stream;
}

TagRecord record(int i, {bool sent = false}) => TagRecord(
    timestamp: 1000 + i,
    tagId: BigInt.from(982000000000000 + i),
    sent: sent,
    typeCode: 1);
