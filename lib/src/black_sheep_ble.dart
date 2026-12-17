import 'dart:async';

import 'black_sheep_scanner.dart';
import 'error_mapping.dart';
import 'errors.dart';
import 'models.dart';
import 'protocol/uuids.dart';
import 'transport/ble_transport.dart';
import 'transport/universal_ble_transport.dart';

/// Entry point: Bluetooth state, permissions, finding and connecting to scanners.
///
/// Create one instance per app.
class BlackSheepBle {
  /// Uses [UniversalBleTransport] unless another [transport] is given.
  BlackSheepBle({BleTransport? transport})
      : _transport = transport ?? UniversalBleTransport();

  final BleTransport _transport;

  /// Adapter state changes.
  Stream<BluetoothState> get bluetoothState => _transport.adapterState;

  Future<BluetoothState> getBluetoothState() =>
      _call('read Bluetooth state', _transport.getAdapterState);

  /// Whether the app has the Bluetooth permissions it needs (Android, Apple).
  Future<bool> hasPermissions() =>
      _call('check permissions', _transport.hasPermissions);

  /// Asks the user for Bluetooth permissions.
  ///
  /// Throws [BlePermissionException] if they are denied. The app must also
  /// declare them; see the README, "Platform setup".
  Future<void> requestPermissions() async {
    try {
      await _transport.requestPermissions();
    } catch (e) {
      final mapped = mapTransportError(e, 'request permissions');
      if (mapped is BluetoothUnavailableException) throw mapped;
      throw BlePermissionException('Bluetooth permission was not granted',
          cause: e);
    }
  }

  /// Scans for Black Sheep scanners (filtered by service UUID, so renamed
  /// scanners are found too).
  ///
  /// Scanning runs while the stream is listened to, or until [timeout]. The
  /// same scanner is reported repeatedly as adverts arrive; key results by
  /// [DiscoveredScanner.deviceId]. Not available on web: use [pickScanner].
  Stream<DiscoveredScanner> scan({Duration? timeout}) {
    StreamSubscription<ScanAdvert>? sub;
    Timer? timer;
    late final StreamController<DiscoveredScanner> out;
    out = StreamController<DiscoveredScanner>(
      onListen: () {
        sub = _transport.scan(BlackSheepUuids.service).listen(
              (a) => out.add(DiscoveredScanner(
                  deviceId: a.deviceId, name: a.name ?? '', rssi: a.rssi)),
              onError: (Object e, StackTrace s) =>
                  out.addError(mapTransportError(e, 'scan'), s),
              onDone: out.close,
            );
        if (timeout != null) {
          timer = Timer(timeout, () async {
            await sub?.cancel();
            await out.close();
          });
        }
      },
      onCancel: () async {
        timer?.cancel();
        await sub?.cancel();
      },
    );
    return out.stream;
  }

  /// Opens the platform's device chooser, showing only Black Sheep scanners.
  ///
  /// This is how scanners are found on web (Chrome and Edge), where background
  /// scanning is not available.
  Future<DiscoveredScanner> pickScanner() async {
    final a = await _call(
        'pick scanner', () => _transport.pickDevice(BlackSheepUuids.service));
    return DiscoveredScanner(
        deviceId: a.deviceId, name: a.name ?? '', rssi: a.rssi);
  }

  /// Connects to the scanner with [deviceId] and sets up the session: sets
  /// the clock, reads ID, firmware version and name, and subscribes to
  /// downloads.
  ///
  /// Throws [ScannerConnectionException] if the link cannot be opened, or
  /// [UnsupportedScannerException] if the device is not a Black Sheep scanner.
  Future<BlackSheepScanner> connect(
    String deviceId, {
    ConnectOptions options = const ConnectOptions(),
  }) =>
      openScanner(_transport, deviceId, options);

  Future<T> _call<T>(String operation, Future<T> Function() body) async {
    try {
      return await body();
    } catch (e) {
      throw mapTransportError(e, operation);
    }
  }
}
