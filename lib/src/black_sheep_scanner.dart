import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'error_mapping.dart';
import 'errors.dart';
import 'models.dart';
import 'protocol/miot_clock.dart';
import 'protocol/scanner_id.dart';
import 'protocol/scanner_name.dart';
import 'protocol/tag_counts.dart';
import 'protocol/tag_record.dart';
import 'protocol/uuids.dart';
import 'serial_queue.dart';
import 'transport/ble_transport.dart';

const _svc = BlackSheepUuids.service;

/// Opens a connection. Used by [BlackSheepBle.connect]; not exported.
Future<BlackSheepScanner> openScanner(
  BleTransport transport,
  String deviceId,
  ConnectOptions options, {
  Duration downloadSettleTime = const Duration(milliseconds: 300),
}) async {
  final scanner = BlackSheepScanner._(transport, deviceId, options, downloadSettleTime);
  await scanner._open();
  return scanner;
}

/// A connection to one Black Sheep scanner. Get one from [BlackSheepBle.connect].
///
/// All GATT operations run one at a time. The object is single-use: after
/// [disconnect] (or [state] becoming [ScannerConnectionState.disconnected])
/// connect again with [BlackSheepBle.connect].
class BlackSheepScanner {
  BlackSheepScanner._(this._transport, this.deviceId, this._options, this._settleTime);

  final BleTransport _transport;
  final ConnectOptions _options;
  final Duration _settleTime;
  final SerialQueue _queue = SerialQueue();

  /// The platform device ID this connection was opened with.
  final String deviceId;

  final _stateController = StreamController<ScannerConnectionState>.broadcast();
  late final _liveController = StreamController<TagRecord>.broadcast(
    onListen: _onLiveListen,
    onCancel: _onLiveCancel,
  );

  ScannerConnectionState _state = ScannerConnectionState.connecting;
  Set<String> _characteristics = const {};
  StreamSubscription<bool>? _linkSub;
  StreamSubscription<Uint8List>? _tagDataSub;
  StreamSubscription<Uint8List>? _tagEventSub;
  Timer? _reconnectTimer;
  int _failedReconnects = 0;
  bool _closed = false;
  bool _liveNotifyOn = false;
  bool _downloadBusy = false;
  _DownloadSession? _download;

  ScannerId? _id;
  String? _firmwareVersion;
  String _name = ScannerName.defaultName;

  /// The scanner's factory identity, read on connect. `null` if the firmware
  /// has no `SCANNER_ID`. Store it with every scan to tell readers apart.
  ScannerId? get id => _id;

  /// Firmware version string (e.g. `1.0.1`), read on connect. `null` if the
  /// firmware has no `FW_VERSION`.
  String? get firmwareVersion => _firmwareVersion;

  /// The advertised name, as last read from the scanner.
  String get name => _name;

  ScannerConnectionState get state => _state;

  /// State changes from now on. Read [state] for the current value.
  Stream<ScannerConnectionState> get stateChanges => _stateController.stream;

  /// Scans as they happen, while connected.
  ///
  /// Notifications are switched on with the first listener and off when the
  /// last one cancels, and survive reconnects. Each scan is already stored on
  /// the scanner; call [ack] once you have saved it, or it is downloaded again
  /// by the next [syncTags].
  Stream<TagRecord> get liveTags => _liveController.stream;

  // ---------------------------------------------------------------- setup

  Future<void> _open() async {
    _linkSub = _transport.connectionChanges(deviceId).listen(_onLinkChange);
    _tagDataSub = _transport.notifications(deviceId, _svc, BlackSheepUuids.tagData).listen(_onTagData);
    _tagEventSub = _transport.notifications(deviceId, _svc, BlackSheepUuids.tagEvent).listen(_onTagEvent);
    try {
      await _establish();
    } catch (_) {
      _closed = true;
      await _transport.disconnect(deviceId);
      await _shutdown();
      rethrow;
    }
  }

  /// Opens the link and sets up the session. Used for connect and reconnect.
  Future<void> _establish() async {
    try {
      await _transport.connect(deviceId, timeout: _options.connectTimeout);
    } catch (e) {
      final mapped = mapTransportError(e, 'connect');
      throw mapped is ScannerOperationException || mapped is NotConnectedException
          ? ScannerConnectionException('Could not connect to $deviceId: ${mapped.message}', cause: e)
          : mapped;
    }
    try {
      _characteristics = await _transport.discoverCharacteristics(deviceId, _svc,
          timeout: _options.operationTimeout);
    } catch (e) {
      throw mapTransportError(e, 'discover services');
    }

    if (_options.setClockOnConnect) await _writeClock(DateTime.now());
    if (_has(BlackSheepUuids.scannerId)) {
      _id = ScannerId.fromBytes(await _read(BlackSheepUuids.scannerId, 'read SCANNER_ID'));
    }
    if (_has(BlackSheepUuids.firmwareVersion)) {
      _firmwareVersion = ascii.decode(
        await _read(BlackSheepUuids.firmwareVersion, 'read FW_VERSION'),
        allowInvalid: true,
      );
    }
    if (_has(BlackSheepUuids.scannerName)) {
      _name = ScannerName.decode(await _read(BlackSheepUuids.scannerName, 'read SCANNER_NAME'));
    }
    // REVIEW: TAG_DATA is subscribed for the whole session because the firmware does not check the CCCD; records sent before subscribing would be lost.
    await _setNotify(BlackSheepUuids.tagData, true);
    if (_liveController.hasListener) {
      _liveNotifyOn = true;
      await _setNotify(BlackSheepUuids.tagEvent, true);
    }

    if (_closed) {
      await _transport.disconnect(deviceId);
      throw const NotConnectedException('Disconnected while connecting');
    }
    _setState(ScannerConnectionState.ready);
  }

  // ------------------------------------------------------- connection loss

  void _onLinkChange(bool connected) {
    if (connected || _closed || _state != ScannerConnectionState.ready) return;
    _onLinkLost();
  }

  void _onLinkLost() {
    _liveNotifyOn = false;
    _download?.fail(const NotConnectedException('Connection lost during download'));
    if (!_options.autoReconnect) {
      unawaited(_close());
      return;
    }
    _failedReconnects = 0;
    _setState(ScannerConnectionState.reconnecting);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    final max = _options.maxReconnectAttempts;
    if (max != null && _failedReconnects >= max) {
      unawaited(_close());
      return;
    }
    _reconnectTimer = Timer(_options.reconnectDelay, _tryReconnect);
  }

  Future<void> _tryReconnect() async {
    if (_closed) return;
    try {
      await _transport.disconnect(deviceId);
      await _establish();
      _failedReconnects = 0;
    } catch (e) {
      if (_closed) return;
      _failedReconnects++;
      developer.log('Reconnect attempt $_failedReconnects failed: $e', name: 'black_sheep_ble');
      _scheduleReconnect();
    }
  }

  /// Closes the connection and stops reconnecting. Safe to call more than once.
  ///
  /// A running download fails with [NotConnectedException]. [liveTags] and
  /// [stateChanges] are closed.
  Future<void> disconnect() => _close();

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    _reconnectTimer?.cancel();
    _download?.fail(const NotConnectedException('Disconnected by the app'));
    await _transport.disconnect(deviceId);
    _setState(ScannerConnectionState.disconnected);
    await _shutdown();
  }

  Future<void> _shutdown() async {
    await _linkSub?.cancel();
    await _tagDataSub?.cancel();
    await _tagEventSub?.cancel();
    await _liveController.close();
    await _stateController.close();
  }

  void _setState(ScannerConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_stateController.isClosed) _stateController.add(next);
  }

  // ------------------------------------------------------------ live tags

  void _onLiveListen() {
    if (_state != ScannerConnectionState.ready || _liveNotifyOn) return;
    _liveNotifyOn = true;
    unawaited(_setNotify(BlackSheepUuids.tagEvent, true).catchError((Object e) {
      _liveNotifyOn = false;
      if (!_liveController.isClosed) _liveController.addError(e);
    }));
  }

  void _onLiveCancel() {
    if (_state != ScannerConnectionState.ready || !_liveNotifyOn) return;
    _liveNotifyOn = false;
    unawaited(_setNotify(BlackSheepUuids.tagEvent, false).catchError((Object _) {}));
  }

  void _onTagEvent(Uint8List value) {
    final record = _parse(value, 'TAG_EVENT');
    if (record != null && !_liveController.isClosed) _liveController.add(record);
  }

  void _onTagData(Uint8List value) {
    final record = _parse(value, 'TAG_DATA');
    if (record == null) return;
    final download = _download;
    if (download == null) {
      developer.log('Dropped TAG_DATA record with no download running: $record', name: 'black_sheep_ble');
      return;
    }
    download.add(record);
  }

  TagRecord? _parse(Uint8List value, String source) {
    try {
      return TagRecord.fromBytes(value);
    } on FormatException catch (e) {
      developer.log('Ignored malformed $source: ${e.message}', name: 'black_sheep_ble');
      return null;
    }
  }

  // ------------------------------------------------------------ public ops

  /// Reads how many scans are stored.
  Future<TagCounts> readCounts() async {
    _ensureReady();
    return _readCounts();
  }

  /// Reads the scanner clock. `null` if it was never set.
  Future<DateTime?> readClock() async {
    _ensureReady();
    final seconds = MiotClock.decode(await _read(BlackSheepUuids.setClock, 'read SET_CLOCK'));
    return seconds == 0 ? null : MiotClock.toDateTime(seconds);
  }

  /// Sets the scanner clock to [time] (default: now). Done automatically on
  /// connect unless [ConnectOptions.setClockOnConnect] is off.
  Future<void> syncClock([DateTime? time]) async {
    _ensureReady();
    await _writeClock(time ?? DateTime.now());
  }

  /// Reads the advertised name.
  Future<String> readName() async {
    _ensureReady();
    _name = ScannerName.decode(await _read(BlackSheepUuids.scannerName, 'read SCANNER_NAME'));
    return _name;
  }

  /// Renames the scanner and returns the name as stored.
  ///
  /// [name] must be 1–26 printable ASCII characters, else [ArgumentError].
  /// Other phones see the new name once this phone disconnects (the scanner
  /// does not advertise while connected).
  Future<String> setName(String name) async {
    final bytes = ScannerName.encode(name);
    _ensureReady();
    await _write(BlackSheepUuids.scannerName, bytes, 'write SCANNER_NAME');
    return readName();
  }

  /// Restores the default name `MIOT-Black-Sheep` and returns it.
  Future<String> resetName() async {
    _ensureReady();
    await _write(BlackSheepUuids.scannerName, const [], 'write SCANNER_NAME');
    return readName();
  }

  /// Downloads stored scans matching [filter], without acknowledging them.
  ///
  /// Completes when as many records arrived as `TAG_COUNT` reported just
  /// before the download. Scans taken during the download come on [liveTags].
  ///
  /// Throws [ScannerBusyException] if a download is already running,
  /// [DownloadIncompleteException] (with the partial records) if the scanner
  /// goes quiet early, or [NotConnectedException] if the link drops.
  Future<List<TagRecord>> downloadTags(
    TagFilter filter, {
    Duration? idleTimeout,
    DownloadProgress? onProgress,
  }) async {
    final records = <TagRecord>[];
    try {
      await for (final record in _startDownload(filter, idleTimeout, onProgress)) {
        records.add(record);
      }
    } on DownloadIncompleteException catch (e) {
      throw DownloadIncompleteException(
        expected: e.expected,
        received: records.length,
        records: List.unmodifiable(records),
      );
    }
    return records;
  }

  /// Downloads every unsynced scan, hands each to [onRecord], and acknowledges
  /// it once [onRecord] completes. Returns how many were saved and acknowledged.
  ///
  /// Save the record permanently in [onRecord]. If it throws, syncing stops,
  /// that record and the rest stay unsynced on the scanner, and the error is
  /// rethrown. The scanner keeps sending the rest of its download for a
  /// moment, so a new download right away may get [ScannerBusyException].
  ///
  /// Throws as [downloadTags]; [DownloadIncompleteException.received] is then
  /// the number acknowledged.
  Future<int> syncTags({
    required FutureOr<void> Function(TagRecord record) onRecord,
    Duration? idleTimeout,
    DownloadProgress? onProgress,
  }) async {
    var acknowledged = 0;
    try {
      // REVIEW: await-for processes one record at a time; arrivals buffer in the session, so slow saves do not trip the idle timeout.
      await for (final record in _startDownload(TagFilter.unsynced, idleTimeout, onProgress)) {
        await onRecord(record);
        await ack(record);
        acknowledged++;
      }
    } on DownloadIncompleteException catch (e) {
      throw DownloadIncompleteException(expected: e.expected, received: acknowledged);
    }
    return acknowledged;
  }

  /// Marks a scan as synced on the scanner. Only [TagRecord.tagId] and
  /// [TagRecord.timestamp] are used.
  ///
  /// The scanner reports success even when no stored scan matched; check
  /// [readCounts] if you need confirmation.
  Future<void> ack(TagRecord record) async {
    _ensureReady();
    await _write(BlackSheepUuids.tagSyncAck, record.toBytes(), 'write TAG_SYNC_ACK');
  }

  /// Deletes the newest stored scan with the same tag ID and timestamp.
  ///
  /// The scanner reports success even when nothing matched.
  Future<void> delete(TagRecord record) async {
    _ensureReady();
    await _write(BlackSheepUuids.deleteTag, record.toBytes(), 'write DELETE_TAG');
  }

  /// Deletes every stored scan. On an SD card they move to the scanner's
  /// deleted-history file; [factoryReset] removes that too.
  Future<void> deleteAll() async {
    _ensureReady();
    await _write(BlackSheepUuids.deleteAllTags, const [0x01], 'write DELETE_ALL_TAGS');
  }

  /// Erases all scan data on the scanner, including deleted history. Cannot
  /// be undone. The name and clock are kept.
  ///
  /// Throws [ScannerBusyException] while a download is running.
  Future<void> factoryReset() async {
    _ensureReady();
    if (_downloadBusy) {
      throw const ScannerBusyException('Wait for the running download to finish before a factory reset');
    }
    await _write(BlackSheepUuids.factoryReset, ascii.encode('delete'), 'write FACTORY_RESET');
  }

  // ------------------------------------------------------------- download

  // REVIEW: Plain function so the busy flag is claimed synchronously; an async* body would only start on listen.
  Stream<TagRecord> _startDownload(TagFilter filter, Duration? idleTimeout, DownloadProgress? onProgress) {
    _ensureReady();
    if (_downloadBusy) {
      throw const ScannerBusyException('A download is already running on this connection');
    }
    _downloadBusy = true;
    return _downloadBody(filter, idleTimeout ?? _options.downloadIdleTimeout, onProgress);
  }

  // See doc/design.md, "Download completion".
  Stream<TagRecord> _downloadBody(TagFilter filter, Duration idleTimeout, DownloadProgress? onProgress) async* {
    _DownloadSession? session;
    try {
      final expected = (await _readCounts()).of(filter);
      if (expected == 0) return;
      session = _DownloadSession(
        expected: expected,
        idleTimeout: idleTimeout,
        settleTime: _settleTime,
        onProgress: onProgress,
      );
      _download = session;
      try {
        await _write(_triggerFor(filter), const [0x01], 'start download');
      } on ScannerOperationException catch (e) {
        throw ScannerBusyException(
          'The scanner refused the download: another download or a firmware update is running',
          cause: e,
        );
      }
      session.start();
      yield* session.stream;
    } finally {
      session?.abandon();
      if (identical(_download, session)) _download = null;
      _downloadBusy = false;
    }
  }

  static String _triggerFor(TagFilter filter) => switch (filter) {
        TagFilter.all => BlackSheepUuids.getAllTags,
        TagFilter.unsynced => BlackSheepUuids.getUnsyncedTags,
        TagFilter.synced => BlackSheepUuids.getSyncedTags,
      };

  // --------------------------------------------------------- GATT helpers

  void _ensureReady() {
    if (_closed) throw const NotConnectedException('The scanner connection is closed');
    if (_state != ScannerConnectionState.ready) {
      throw NotConnectedException('The scanner is ${_state.name}');
    }
  }

  bool _has(String characteristic) => _characteristics.contains(characteristic);

  Future<TagCounts> _readCounts() async =>
      TagCounts.fromBytes(await _read(BlackSheepUuids.tagCount, 'read TAG_COUNT'));

  Future<void> _writeClock(DateTime time) =>
      _write(BlackSheepUuids.setClock, MiotClock.encode(MiotClock.toMiotSeconds(time)), 'write SET_CLOCK');

  Future<Uint8List> _read(String characteristic, String operation) =>
      _gatt(characteristic, operation, () => _transport.read(deviceId, _svc, characteristic,
          timeout: _options.operationTimeout));

  Future<void> _write(String characteristic, List<int> value, String operation) =>
      _gatt(characteristic, operation, () => _transport.write(deviceId, _svc, characteristic, value,
          timeout: _options.operationTimeout));

  Future<void> _setNotify(String characteristic, bool enabled) => _gatt(
        characteristic,
        '${enabled ? 'subscribe' : 'unsubscribe'} $characteristic',
        () => _transport.setNotify(deviceId, _svc, characteristic, enabled,
            timeout: _options.operationTimeout),
      );

  Future<T> _gatt<T>(String characteristic, String operation, Future<T> Function() call) {
    if (!_has(characteristic)) {
      return Future.error(UnsupportedScannerException(
          '$operation: the scanner firmware has no characteristic $characteristic'));
    }
    return _queue.run(() async {
      try {
        return await call();
      } catch (e) {
        throw mapTransportError(e, operation);
      }
    });
  }
}

/// Collects one download's records and decides when it is finished.
class _DownloadSession {
  _DownloadSession({
    required this.expected,
    required this.idleTimeout,
    required this.settleTime,
    this.onProgress,
  });

  final int expected;
  final Duration idleTimeout;
  final Duration settleTime;
  final DownloadProgress? onProgress;

  // Single-subscription: buffers records while the consumer is busy.
  final _out = StreamController<TagRecord>();
  int _received = 0;
  Timer? _timer;
  bool _finished = false;

  Stream<TagRecord> get stream => _out.stream;

  void start() => _arm();

  void add(TagRecord record) {
    if (_finished) return;
    _received++;
    _out.add(record);
    onProgress?.call(_received, expected);
    _arm();
  }

  void _arm() {
    _timer?.cancel();
    if (_received >= expected) {
      // REVIEW: Short settle wait after reaching the count catches a scan stored between the TAG_COUNT read and the scanner's snapshot.
      _timer = Timer(settleTime, _complete);
    } else {
      _timer = Timer(idleTimeout,
          () => fail(DownloadIncompleteException(expected: expected, received: _received)));
    }
  }

  void _complete() {
    if (_finished) return;
    _finished = true;
    _timer?.cancel();
    _out.close();
  }

  void fail(Object error) {
    if (_finished) return;
    _finished = true;
    _timer?.cancel();
    _out.addError(error);
    _out.close();
  }

  void abandon() {
    _finished = true;
    _timer?.cancel();
  }
}
