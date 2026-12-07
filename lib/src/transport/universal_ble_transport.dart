import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show PlatformException;
import 'package:universal_ble/universal_ble.dart' as ub;

import '../models.dart';
import 'ble_transport.dart';

/// [BleTransport] on top of the `universal_ble` plugin (all Flutter platforms).
class UniversalBleTransport implements BleTransport {
  UniversalBleTransport();

  // REVIEW: Android blocks apps that start more than 5 scans in 30 s (SCAN_FAILED_SCANNING_TOO_FREQUENTLY); we allow 4 to keep a margin. Static because the limit is per app.
  static const _scanWindow = Duration(seconds: 30);
  static const _maxScansPerWindow = 4;
  static final List<DateTime> _androidScanStarts = [];

  static const _androidConnectAttempts = 3;
  static const _androidRetryDelay = Duration(seconds: 2);
  static const _androidMtu = 247;
  static const _androidMtuDelay = Duration(milliseconds: 250);

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Stream<BluetoothState> get adapterState => ub.UniversalBle.availabilityStream.map(_mapState);

  @override
  Future<BluetoothState> getAdapterState() =>
      _guard(() async => _mapState(await ub.UniversalBle.getBluetoothAvailabilityState()));

  @override
  Future<bool> hasPermissions() => _guard(() => ub.UniversalBle.hasPermissions());

  @override
  Future<void> requestPermissions() => _guard(() => ub.UniversalBle.requestPermissions());

  @override
  Stream<ScanAdvert> scan(String serviceUuid) {
    StreamSubscription<ub.BleDevice>? results;
    var cancelled = false;
    late final StreamController<ScanAdvert> out;
    out = StreamController<ScanAdvert>(
      onListen: () async {
        results = ub.UniversalBle.scanStream.listen((d) {
          if (!out.isClosed) out.add(ScanAdvert(deviceId: d.deviceId, name: d.name, rssi: d.rssi));
        });
        try {
          await _androidScanCooldown();
          if (cancelled) return;
          await ub.UniversalBle.startScan(
            scanFilter: ub.ScanFilter(withServices: [serviceUuid]),
            platformConfig: ub.PlatformConfig(
              // REVIEW: legacy: true because the scanner uses BLE 4.x advertising; without it Android only scans extended ads (scanner_app found the same with flutter_blue_plus).
              android: ub.AndroidOptions(scanMode: ub.AndroidScanMode.lowLatency, legacy: true),
              web: ub.WebOptions(optionalServices: [serviceUuid]),
            ),
          );
        } catch (e, s) {
          if (!out.isClosed) {
            out.addError(_map(e), s);
            await results?.cancel();
            await out.close();
          }
        }
      },
      onCancel: () async {
        cancelled = true;
        await results?.cancel();
        try {
          await ub.UniversalBle.stopScan();
        } catch (_) {}
      },
    );
    return out.stream;
  }

  Future<void> _androidScanCooldown() async {
    if (!_isAndroid) return;
    final now = DateTime.now();
    _androidScanStarts.removeWhere((t) => now.difference(t) >= _scanWindow);
    if (_androidScanStarts.length >= _maxScansPerWindow) {
      final wait = _scanWindow - now.difference(_androidScanStarts.first);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    _androidScanStarts.add(DateTime.now());
  }

  @override
  Future<ScanAdvert> pickDevice(String serviceUuid) => _guard(() async {
        final d = await ub.UniversalBle.requestDevice(
          scanFilter: ub.ScanFilter(withServices: [serviceUuid]),
          platformConfig: ub.PickerPlatformConfig(
            web: ub.WebOptions(optionalServices: [serviceUuid]),
          ),
        );
        return ScanAdvert(deviceId: d.deviceId, name: d.name, rssi: d.rssi);
      });

  @override
  Future<void> connect(String deviceId, {required Duration timeout}) async {
    final attempts = _isAndroid ? _androidConnectAttempts : 1;
    for (var attempt = 1;; attempt++) {
      try {
        await ub.UniversalBle.connect(deviceId, timeout: timeout);
        break;
      } catch (e) {
        final error = _map(e);
        // REVIEW: Android often fails the first connect to an ESP32 with GATT 133; retry like scanner_app, but not on timeout (out of range) or permission/adapter problems.
        final retry = attempt < attempts &&
            error.kind != BleTransportError.timeout &&
            error.kind != BleTransportError.permission &&
            error.kind != BleTransportError.unavailable;
        if (!retry) throw error;
        await ub.UniversalBle.disconnect(deviceId);
        await Future<void>.delayed(_androidRetryDelay);
      }
    }
    if (_isAndroid) {
      // REVIEW: scanner_app requests MTU 247 after a short delay instead of during connect (a common GATT 133 cause). Tag data fits the default MTU, so failure is ignored.
      await Future<void>.delayed(_androidMtuDelay);
      try {
        await ub.UniversalBle.requestMtu(deviceId, _androidMtu, timeout: timeout);
      } catch (_) {}
    }
  }

  @override
  Future<void> disconnect(String deviceId) async {
    try {
      await ub.UniversalBle.disconnect(deviceId);
    } catch (_) {}
  }

  @override
  Stream<bool> connectionChanges(String deviceId) => ub.UniversalBle.connectionStream(deviceId);

  @override
  Future<Set<String>> discoverCharacteristics(
    String deviceId,
    String serviceUuid, {
    required Duration timeout,
  }) =>
      _guard(() async {
        final services = await ub.UniversalBle.discoverServices(deviceId, timeout: timeout);
        for (final service in services) {
          if (service.uuid.toLowerCase() == serviceUuid) {
            return {for (final c in service.characteristics) c.uuid.toLowerCase()};
          }
        }
        throw BleTransportException(BleTransportError.notFound, 'Service $serviceUuid not found');
      });

  @override
  Future<Uint8List> read(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required Duration timeout,
  }) =>
      _guard(() => ub.UniversalBle.read(deviceId, serviceUuid, characteristicUuid, timeout: timeout));

  @override
  Future<void> write(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    required Duration timeout,
  }) =>
      _guard(() => ub.UniversalBle.write(
            deviceId,
            serviceUuid,
            characteristicUuid,
            Uint8List.fromList(value),
            withoutResponse: false,
            timeout: timeout,
          ));

  @override
  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    bool enabled, {
    required Duration timeout,
  }) =>
      _guard(() => enabled
          ? ub.UniversalBle.subscribeNotifications(deviceId, serviceUuid, characteristicUuid,
              timeout: timeout)
          : ub.UniversalBle.unsubscribe(deviceId, serviceUuid, characteristicUuid, timeout: timeout));

  @override
  Stream<Uint8List> notifications(String deviceId, String serviceUuid, String characteristicUuid) =>
      ub.UniversalBle.characteristicValueStream(deviceId, characteristicUuid, serviceId: serviceUuid);

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } catch (e) {
      throw _map(e);
    }
  }

  static BluetoothState _mapState(ub.AvailabilityState s) => switch (s) {
        ub.AvailabilityState.unknown => BluetoothState.unknown,
        ub.AvailabilityState.resetting => BluetoothState.resetting,
        ub.AvailabilityState.unsupported => BluetoothState.unsupported,
        ub.AvailabilityState.unauthorized => BluetoothState.unauthorized,
        ub.AvailabilityState.poweredOff => BluetoothState.poweredOff,
        ub.AvailabilityState.poweredOn => BluetoothState.poweredOn,
      };

  static BleTransportException _map(Object e) {
    if (e is BleTransportException) return e;
    if (e is TimeoutException) {
      return BleTransportException(BleTransportError.timeout, e.message ?? 'Timed out', cause: e);
    }
    if (e is ub.UniversalBleException) {
      final kind = switch (e.code) {
        ub.UniversalBleErrorCode.deviceDisconnected ||
        ub.UniversalBleErrorCode.connectionTerminated =>
          BleTransportError.disconnected,
        ub.UniversalBleErrorCode.connectionTimeout ||
        ub.UniversalBleErrorCode.operationTimeout =>
          BleTransportError.timeout,
        ub.UniversalBleErrorCode.bluetoothNotAvailable ||
        ub.UniversalBleErrorCode.bluetoothNotEnabled =>
          BleTransportError.unavailable,
        ub.UniversalBleErrorCode.bluetoothNotAllowed ||
        ub.UniversalBleErrorCode.bluetoothUnauthorized =>
          BleTransportError.permission,
        ub.UniversalBleErrorCode.notSupported ||
        ub.UniversalBleErrorCode.notImplemented ||
        ub.UniversalBleErrorCode.operationNotSupported =>
          BleTransportError.notSupported,
        ub.UniversalBleErrorCode.serviceNotFound ||
        ub.UniversalBleErrorCode.characteristicNotFound =>
          BleTransportError.notFound,
        _ => BleTransportError.gatt,
      };
      return BleTransportException(kind, e.message, attErrorCode: _attCode(e), cause: e);
    }
    if (e is PlatformException) {
      return BleTransportException(BleTransportError.gatt, e.message ?? e.code, cause: e);
    }
    return BleTransportException(BleTransportError.other, e.toString(), cause: e);
  }

  // REVIEW: Best effort: universal_ble puts the raw ATT code in `details` on some platforms (changelog 3.1.2); the exact shape is unverified, so only an int is trusted.
  static int? _attCode(ub.UniversalBleException e) {
    final details = e.details;
    if (details is int) return details;
    if (e.code == ub.UniversalBleErrorCode.invalidAttributeLength) return 0x0D;
    return null;
  }
}
