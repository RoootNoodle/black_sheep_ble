# black_sheep_ble

Flutter package for the **MIOT Black Sheep** RFID scanner over Bluetooth LE.
Find scanners, receive tags as they are scanned, download and acknowledge
stored tags, delete them, and rename the scanner, without dealing with GATT
details.

```dart
final ble = BlackSheepBle();
final found = await ble.scan(timeout: const Duration(seconds: 10)).first;
final scanner = await ble.connect(found.deviceId);   // clock is set for you

scanner.liveTags.listen((tag) async {
  await db.save(tag, scannerId: scanner.id);
  await scanner.ack(tag);                             // only after it is saved
});

await scanner.syncTags(onRecord: (tag) => db.save(tag, scannerId: scanner.id));
```

## Contents

- [Compatibility](#compatibility)
- [Install](#install)
- [Platform setup](#platform-setup)
- [Usage](#usage)
- [Errors](#errors)
- [Limits](#limits)
- [Further reading](#further-reading)

## Compatibility

| Package | Scanner firmware | Notes |
|---|---|---|
| 0.1.x | 1.0.x | Everything except firmware update (OTA). |

`FW_VERSION`, `SCANNER_ID`, `DELETE_TAG` and `FACTORY_RESET` are optional: on
older firmware the matching getter is `null` or the method throws
`UnsupportedScannerException`.

| Platform | Finding scanners | Notes |
|---|---|---|
| Android | `scan()` | Android 5+; see permissions below. |
| iOS, macOS | `scan()` | `deviceId` is a per-phone UUID, not the MAC. |
| Windows | `scan()` | Windows 10 or later. |
| Linux | `scan()` | Needs BlueZ running. |
| Web | `pickScanner()` | Chrome or Edge, served over https or localhost. The browser shows its own device chooser; there is no background scan. |

The BLE layer is [`universal_ble`](https://pub.dev/packages/universal_ble)
(BSD-3-Clause, free for commercial use).

## Install

```sh
flutter pub add black_sheep_ble
```

Or add it to `pubspec.yaml` yourself:

```yaml
dependencies:
  black_sheep_ble: ^0.1.1
```

## Platform setup

The app must declare Bluetooth permissions; the package cannot do it for you.

**Android**: `android/app/src/main/AndroidManifest.xml`, inside `<manifest>`:

```xml
<uses-permission android:name="android.permission.BLUETOOTH_SCAN"
    android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<!-- Android 11 and older -->
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
```

**iOS and macOS**: `Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Connects to your Black Sheep RFID scanner.</string>
```

**macOS** also needs, in `macos/Runner/DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>com.apple.security.device.bluetooth</key>
<true/>
```

**Windows, Linux, web**: nothing to declare.

At runtime, call `ble.requestPermissions()` before scanning (Android 12+ and
iOS show a prompt).

## Usage

### Find and connect

```dart
final ble = BlackSheepBle();                 // one per app

if (await ble.getBluetoothState() != BluetoothState.poweredOn) { /* ask the user */ }
if (!await ble.hasPermissions()) await ble.requestPermissions();

// Native: results repeat as adverts arrive; key them by deviceId.
final sub = ble.scan(timeout: const Duration(seconds: 15)).listen((s) {
  print('${s.name} ${s.deviceId} ${s.rssi}');
});

// Web: the browser's chooser.
final picked = await ble.pickScanner();

final scanner = await ble.connect(deviceId);
print(scanner.id);               // ScannerId, e.g. 00000000-0000-0000-0000-aabbccddeeff
print(scanner.firmwareVersion);  // e.g. 1.0.1
print(scanner.name);
```

Scanning filters on the service UUID, so renamed scanners are found too.

`connect()` sets the scanner clock to the phone's time (scans taken while the
clock is unset get a wrong timestamp), reads the ID, firmware version and name,
and subscribes to download data. Options are in `ConnectOptions`.

### Live tags

```dart
final sub = scanner.liveTags.listen((tag) async {
  await db.save(tag, scannerId: scanner.id);
  await scanner.ack(tag);
});
```

Every scan is stored on the scanner first, then sent live. **Acknowledge it
with `ack()` once you have saved it**; until then it stays "unsynced" and the
next `syncTags()` delivers it again. Live notifications are switched on when
you start listening and off when you cancel.

### Sync stored tags

`syncTags` downloads every unsynced scan, calls `onRecord` for each one, and
acknowledges it **after** `onRecord` completes:

```dart
final count = await scanner.syncTags(
  onRecord: (tag) => db.save(tag, scannerId: scanner.id),
  onProgress: (received, expected) => print('$received / $expected'),
);
```

If `onRecord` throws, syncing stops and the error is rethrown. Already
acknowledged scans are safe; the rest stay unsynced for next time.

### Download without acknowledging

```dart
final all = await scanner.downloadTags(TagFilter.all);         // or unsynced / synced
await scanner.ack(all.first);                                   // acknowledge yourself
```

### Records

| `TagRecord` member | Meaning |
|---|---|
| `tagId` (`BigInt`) | RFID number. `tagIdString` in decimal, `tagIdPadded` zero-padded to 15 digits (ISO 11784). |
| `scannedAt` | Scan time, UTC. `timestamp` is the raw scanner value. |
| `sent` | Acknowledged by a phone before this download. |
| `type` | `rfid` / `simulator` on live tags; always `unknown` on downloaded tags (the scanner does not store it). |

`tagId` + `timestamp` identify one scan; `isSameScan()` compares them.
Store `scanner.id` with each record to tell scanners apart.

### Other operations

```dart
await scanner.readCounts();            // TagCounts(all, unsynced, synced)
await scanner.setName('Gate-2');       // 1–26 printable ASCII; returns stored name
await scanner.resetName();             // back to MIOT-Black-Sheep
await scanner.readClock();             // DateTime? (null = never set)
await scanner.delete(tag);             // one scan
await scanner.deleteAll();             // all scans
await scanner.factoryReset();          // all scan data incl. deleted history; irreversible
await scanner.disconnect();
```

A new name is advertised once the phone disconnects; the scanner does not
advertise while connected.

### Connection state and reconnecting

```dart
scanner.stateChanges.listen((state) => print(state)); // ready, reconnecting, disconnected
```

If the link drops, the package reconnects in the background (every 10 s by
default), sets the clock again and restores live notifications. While
`reconnecting`, operations throw `NotConnectedException`; a running download
fails with it. Turn this off or limit it with `ConnectOptions(autoReconnect:
false)` or `maxReconnectAttempts`. After `disconnect()` the object is closed;
call `ble.connect()` again for a new connection.

## Errors

All failures are `BlackSheepException` subclasses; bad arguments throw `ArgumentError`.

| Exception | When | What to do |
|---|---|---|
| `BluetoothUnavailableException` | Bluetooth off or missing | Ask the user to turn it on. |
| `BlePermissionException` | Permission missing or denied | Explain and ask again, or open settings. |
| `ScannerConnectionException` | Link could not be opened | Check range; retry. |
| `NotConnectedException` | Closed, reconnecting, or link lost mid-operation | Wait for `ready`, or reconnect. |
| `UnsupportedScannerException` | Not a Black Sheep, or firmware lacks the feature | Update the scanner firmware. |
| `ScannerBusyException` | A download is already running, or a firmware update is in progress | Retry in a few seconds. |
| `DownloadIncompleteException` | Scanner went quiet before the expected count | Retry; `records` holds what arrived. |
| `ScannerOperationException` | Any other read/write failure or timeout | Check `operation` and `attErrorCode`. |

## Limits

These come from the scanner firmware:

- **One phone at a time.** The scanner stops advertising while connected.
  Disconnect when done so others can connect.
- **No security yet.** Any phone in range can connect and use every
  operation, including factory reset.
- **No end-of-download marker.** Downloads end by comparing with `TAG_COUNT`
  plus an idle timeout (`ConnectOptions.downloadIdleTimeout`, 10 s).
- **Acknowledge and delete always report success**, even if nothing matched.
  Use `readCounts()` to confirm.
- **Abandoned downloads keep running on the scanner** for a moment; a new
  download right after may get `ScannerBusyException`.
- **No firmware update** in this package.

## Further reading

- [doc/app_guide.md](doc/app_guide.md): how to build an app around the
  package (structure, connect flow, storing scans, errors, lifecycle). AI
  assistants: see [llms.txt](llms.txt).
- [doc/protocol.md](doc/protocol.md): GATT table and byte layouts.
- [doc/design.md](doc/design.md): how the package works inside (operation
  queue, download completion, connection state machine, Android workarounds).
- [example/](example/): a complete app.
- Custom BLE stack: implement `BleTransport` and pass it to
  `BlackSheepBle(transport: ...)`.
