import 'dart:convert';

import 'package:black_sheep_ble/black_sheep_ble.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

Future<void> settle([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late FakeTransport fake;
  late BlackSheepBle ble;

  setUp(() {
    fake = FakeTransport();
    ble = BlackSheepBle(transport: fake);
  });

  Future<BlackSheepScanner> connect(
          [ConnectOptions options = const ConnectOptions()]) =>
      ble.connect(FakeTransport.deviceId, options: options);

  group('connect', () {
    test('sets the clock, reads identity and subscribes to downloads only',
        () async {
      final s = await connect();

      expect(s.state, ScannerConnectionState.ready);
      expect(s.id.toString(), '00000000-0000-0000-0000-aabbccddeeff');
      expect(s.firmwareVersion, '1.0.1');
      expect(s.name, 'MIOT-Black-Sheep');

      final clock =
          MiotClock.decode(fake.writesTo(BlackSheepUuids.setClock).single);
      expect(clock, closeTo(MiotClock.toMiotSeconds(DateTime.now()), 5));
      expect(fake.notifyEnabled, {BlackSheepUuids.tagData});
    });

    test('skips the clock when told to', () async {
      await connect(const ConnectOptions(setClockOnConnect: false));
      expect(fake.writesTo(BlackSheepUuids.setClock), isEmpty);
    });

    test('older firmware without optional characteristics still connects',
        () async {
      fake.characteristics.removeAll(
          {BlackSheepUuids.firmwareVersion, BlackSheepUuids.scannerId});
      final s = await connect();
      expect(s.firmwareVersion, isNull);
      expect(s.id, isNull);
    });

    test('a device without the service is rejected and disconnected', () async {
      fake.hasService = false;
      await expectLater(connect(), throwsA(isA<UnsupportedScannerException>()));
      expect(fake.connected, isFalse);
    });

    test('a failed link is a ScannerConnectionException', () async {
      fake.failNextConnects = 1;
      await expectLater(connect(), throwsA(isA<ScannerConnectionException>()));
    });
  });

  group('liveTags', () {
    test('subscribes on first listener and unsubscribes on the last cancel',
        () async {
      final s = await connect();
      final received = <TagRecord>[];
      final sub = s.liveTags.listen(received.add);
      await settle();
      expect(fake.notifyEnabled, contains(BlackSheepUuids.tagEvent));

      fake.scanTag(record(1));
      await settle();
      expect(received, [record(1)]);

      await sub.cancel();
      await settle();
      expect(fake.notifyEnabled, isNot(contains(BlackSheepUuids.tagEvent)));
    });

    test('ack marks a live scan as synced', () async {
      final s = await connect();
      final first = s.liveTags.first;
      await settle();
      fake.scanTag(record(1));
      await s.ack(await first);
      expect(fake.stored.single.sent, isTrue);
    });
  });

  group('downloadTags', () {
    test('returns every matching record once the count is reached', () async {
      fake.stored = [record(1), record(2, sent: true), record(3)];
      final s = await connect();
      final progress = <int>[];

      final all = await s.downloadTags(TagFilter.all,
          onProgress: (n, of) => progress.add(n));
      expect(all, fake.stored);
      expect(progress, [1, 2, 3]);

      expect(await s.downloadTags(TagFilter.unsynced), [record(1), record(3)]);
      expect(await s.downloadTags(TagFilter.synced), [record(2, sent: true)]);
      expect(fake.stored.where((r) => r.sent), hasLength(1),
          reason: 'download must not ack');
    });

    test('returns empty without triggering when there is nothing to send',
        () async {
      final s = await connect();
      expect(await s.downloadTags(TagFilter.all), isEmpty);
      expect(fake.writesTo(BlackSheepUuids.getAllTags), isEmpty);
    });

    test('fails with the partial records when the scanner goes quiet',
        () async {
      fake.stored = [record(1), record(2), record(3)];
      fake.dumpStopAfter = 2;
      final s = await connect();
      await expectLater(
        s.downloadTags(TagFilter.all,
            idleTimeout: const Duration(milliseconds: 100)),
        throwsA(isA<DownloadIncompleteException>()
            .having((e) => e.expected, 'expected', 3)
            .having((e) => e.received, 'received', 2)
            .having((e) => e.records, 'records', [record(1), record(2)])),
      );
    });

    test('rejects a second download while one runs', () async {
      fake.stored = [record(1)];
      final s = await connect();
      final first = s.downloadTags(TagFilter.all);
      await expectLater(
          s.downloadTags(TagFilter.all), throwsA(isA<ScannerBusyException>()));
      expect(await first, [record(1)]);
    });

    test('maps a scanner refusal to ScannerBusyException', () async {
      fake.stored = [record(1)];
      fake.rejectNextTrigger = true;
      final s = await connect();
      await expectLater(
          s.downloadTags(TagFilter.all), throwsA(isA<ScannerBusyException>()));
      expect(await s.downloadTags(TagFilter.all), [record(1)],
          reason: 'busy flag must be released');
    });

    test('fails with NotConnectedException when the link drops', () async {
      fake.stored = [record(1), record(2), record(3)];
      final s = await connect(const ConnectOptions(autoReconnect: false));
      await expectLater(
        s.downloadTags(TagFilter.all, onProgress: (n, _) {
          if (n == 1) fake.dropLink();
        }),
        throwsA(isA<NotConnectedException>()),
      );
    });
  });

  group('syncTags', () {
    test('acks each record only after onRecord has finished', () async {
      fake.stored = [record(1), record(2, sent: true), record(3), record(4)];
      final s = await connect();
      final saved = <TagRecord>[];

      final count = await s.syncTags(onRecord: (r) async {
        expect(
            fake.writesTo(BlackSheepUuids.tagSyncAck), hasLength(saved.length),
            reason: 'record must not be acked before it is saved');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        saved.add(r);
      });

      expect(count, 3);
      expect(saved, [record(1), record(3), record(4)]);
      expect(fake.stored.every((r) => r.sent), isTrue);
    });

    test('stops acking and rethrows when onRecord fails', () async {
      fake.stored = [record(1), record(2), record(3)];
      final s = await connect();

      await expectLater(
        s.syncTags(onRecord: (r) {
          if (r == record(2)) throw StateError('disk full');
        }),
        throwsStateError,
      );
      expect(fake.stored.map((r) => r.sent), [true, false, false]);
    });

    test('a slow onRecord does not trip the idle timeout', () async {
      fake.stored = [record(1), record(2), record(3)];
      final s = await connect();
      final count = await s.syncTags(
        idleTimeout: const Duration(milliseconds: 50),
        onRecord: (_) => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      expect(count, 3);
    });
  });

  group('settings and deletes', () {
    test('setName validates, writes and returns the stored name', () async {
      final s = await connect();
      await expectLater(s.setName('x' * 27), throwsArgumentError);
      expect(fake.writesTo(BlackSheepUuids.scannerName), isEmpty);

      expect(await s.setName('Gate-2'), 'Gate-2');
      expect(s.name, 'Gate-2');
      expect(await s.resetName(), ScannerName.defaultName);
    });

    test('readClock returns null when unset and the time when set', () async {
      final s = await connect(const ConnectOptions(setClockOnConnect: false));
      expect(await s.readClock(), isNull);
      await s.syncClock(DateTime.utc(2026, 3, 15, 8, 30));
      expect(await s.readClock(), DateTime.utc(2026, 3, 15, 8, 30));
    });

    test('delete, deleteAll and counts', () async {
      fake.stored = [record(1), record(2, sent: true), record(3)];
      final s = await connect();
      expect(await s.readCounts(),
          const TagCounts(all: 3, unsynced: 2, synced: 1));

      await s.delete(record(2).copyWith(sent: false, typeCode: 0));
      expect(fake.stored, [record(1), record(3)]);

      await s.deleteAll();
      expect(await s.readCounts(),
          const TagCounts(all: 0, unsynced: 0, synced: 0));
    });

    test('factoryReset writes exactly "delete"', () async {
      fake.stored = [record(1)];
      final s = await connect();
      await s.factoryReset();
      expect(fake.writesTo(BlackSheepUuids.factoryReset).single,
          ascii.encode('delete'));
      expect(fake.stored, isEmpty);
    });

    test('a missing characteristic throws UnsupportedScannerException',
        () async {
      fake.characteristics.remove(BlackSheepUuids.factoryReset);
      final s = await connect();
      await expectLater(
          s.factoryReset(), throwsA(isA<UnsupportedScannerException>()));
    });
  });

  group('connection loss', () {
    const fast = ConnectOptions(reconnectDelay: Duration(milliseconds: 10));

    test('reconnects, sets the clock again and restores live notifications',
        () async {
      final s = await connect(
          const ConnectOptions(reconnectDelay: Duration(milliseconds: 60)));
      final states = <ScannerConnectionState>[];
      s.stateChanges.listen(states.add);
      s.liveTags.listen((_) {});
      await settle();

      fake.dropLink();
      await settle(10);
      expect(s.state, isNot(ScannerConnectionState.ready));
      await expectLater(s.readCounts(), throwsA(isA<NotConnectedException>()));

      await settle(200);
      expect(states,
          [ScannerConnectionState.reconnecting, ScannerConnectionState.ready]);
      expect(fake.writesTo(BlackSheepUuids.setClock), hasLength(2));
      expect(fake.notifyEnabled,
          {BlackSheepUuids.tagData, BlackSheepUuids.tagEvent});
    });

    test('keeps retrying after failed attempts', () async {
      final s = await connect(fast);
      fake.failNextConnects = 2;
      fake.dropLink();
      await settle(200);
      expect(s.state, ScannerConnectionState.ready);
      expect(fake.connectCalls, 4);
    });

    test('gives up after maxReconnectAttempts', () async {
      final s = await connect(const ConnectOptions(
        reconnectDelay: Duration(milliseconds: 10),
        maxReconnectAttempts: 2,
      ));
      fake.failNextConnects = 100;
      fake.dropLink();
      await settle(200);
      expect(s.state, ScannerConnectionState.disconnected);
      expect(fake.connectCalls, 3);
    });

    test('without autoReconnect the connection closes', () async {
      final s = await connect(const ConnectOptions(autoReconnect: false));
      fake.dropLink();
      await settle();
      expect(s.state, ScannerConnectionState.disconnected);
      expect(fake.connectCalls, 1);
    });
  });

  test('disconnect closes streams and blocks further use', () async {
    final s = await connect();
    final liveDone = expectLater(s.liveTags, emitsDone);
    await s.disconnect();
    await liveDone;
    expect(s.state, ScannerConnectionState.disconnected);
    expect(fake.connected, isFalse);
    await expectLater(s.readCounts(), throwsA(isA<NotConnectedException>()));
    await s.disconnect();
  });

  test('scan maps adverts to DiscoveredScanner', () async {
    final found = await ble.scan().first;
    expect(found.deviceId, FakeTransport.deviceId);
    expect(found.name, 'MIOT-Black-Sheep');
  });
}
