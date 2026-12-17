<!-- REVIEW: New page. App-building advice only; the README stays the API reference, so nothing here repeats its tables. -->
# App guide

How to build an app around `black_sheep_ble`: where the code goes, in what
order to call things, and what never to do. Read the [README](../README.md)
first for install, platform setup and what each method does.

Using an AI coding assistant? Point it at [`llms.txt`](../llms.txt); see
[Working with an AI assistant](#working-with-an-ai-assistant).

## Contents

- [The golden rule: save, then acknowledge](#the-golden-rule-save-then-acknowledge)
- [Where the code goes](#where-the-code-goes)
- [Connect flow](#connect-flow)
- [Storing scans](#storing-scans)
- [Live tags and sync together](#live-tags-and-sync-together)
- [Connection state in the UI](#connection-state-in-the-ui)
- [Handling errors](#handling-errors)
- [Finishing and app lifecycle](#finishing-and-app-lifecycle)
- [Testing your app without a scanner](#testing-your-app-without-a-scanner)
- [What the package does not do](#what-the-package-does-not-do)
- [Working with an AI assistant](#working-with-an-ai-assistant)

## The golden rule: save, then acknowledge

Every scan is stored on the scanner until a phone acknowledges it. An
acknowledged scan is never sent by `syncTags()` again. So:

- **Acknowledge only after the scan is saved permanently** (database written,
  not just held in memory or in a widget's state).
- Prefer `syncTags(onRecord: ...)`: it acknowledges each record only after
  `onRecord` completes. Use `downloadTags()` + `ack()` only if you need to
  look at the records before deciding what to keep.
- Never call `delete()`, `deleteAll()` or `factoryReset()` unless the user
  asked for it. They cannot be undone.

If your app crashes between saving and acknowledging, the scan arrives again
next time. That is by design: it may be delivered twice, never lost.

## Where the code goes

```mermaid
flowchart LR
    UI[Widgets] --> S[Your scanner service]
    S --> BSB[BlackSheepBle<br/>one per app]
    S --> SC[BlackSheepScanner<br/>one per connection]
    S --> DB[(Your database)]
```

- Create **one `BlackSheepBle`** for the whole app and share it through
  whatever your app already uses (Provider, Riverpod, get_it, a plain
  top-level field).
- Put the connected `BlackSheepScanner` in **one service or controller**, not
  in a widget. A widget can be disposed while a sync is running; the service
  keeps the connection, subscriptions and saving logic together.
- Widgets read the service's state and call its methods. They never call
  `ack()` themselves.

## Connect flow

The usual order:

1. Check the adapter: `await ble.getBluetoothState()` must be `poweredOn`.
2. Check permissions: `if (!await ble.hasPermissions()) await ble.requestPermissions();`
3. Find the scanner: `ble.scan(timeout: ...)` on native, `ble.pickScanner()`
   on web (`kIsWeb`). Scan results repeat; key them by `deviceId`.
4. Cancel the scan subscription, then `ble.connect(deviceId)`. The clock is
   set for you.
5. Run `syncTags()` to collect what was scanned while no phone was connected.
6. Start listening to `liveTags`.

```dart
final scanner = await ble.connect(found.deviceId);
await scanner.syncTags(onRecord: saveScan);
liveSubscription = scanner.liveTags.listen(onLiveScan);
```

To reconnect to the same scanner on the next app start, save its `deviceId`
and pass it straight to `connect()`. On iOS and macOS the `deviceId` is a
per-phone UUID, so do not share it between devices; use `scanner.id` for that.

## Storing scans

Make saving **safe to repeat**: the same scan can arrive twice (see the
golden rule, and the next section). Use this as the unique key:

| Part | Why |
|---|---|
| `scanner.id.toString()` | Tells scanners apart. Same on every phone. |
| `record.tagIdString` | The RFID number. A `BigInt`; store it as text, it does not fit every database integer type. |
| `record.timestamp` | Seconds on the scanner clock. Together with `tagId` it identifies one scan. |

```dart
Future<void> saveScan(TagRecord record) => database.insertOrIgnore(
      scannerId: scanner.id.toString(),
      tagId: record.tagIdString,
      timestamp: record.timestamp,
      scannedAt: record.scannedAt, // UTC
    );
```

`scanner.id` is `null` on firmware without `SCANNER_ID`. If you support such
firmware, fall back to something your app controls (for example a name the
user gave the scanner), not to `deviceId`, which differs between phones.

## Live tags and sync together

- A live scan is already stored on the scanner. Save it, then `ack()` it. If
  the `ack()` fails, do nothing: the next `syncTags()` delivers it again and
  your insert-or-ignore drops the duplicate.
- Scans taken during a sync arrive on `liveTags`. A scan near the start of a
  sync can arrive on both; again, the unique key handles it.
- Only one download runs at a time. A second `syncTags()` or `downloadTags()`
  throws `ScannerBusyException`, so disable the sync button while one runs.

```dart
Future<void> onLiveScan(TagRecord record) async {
  await saveScan(record);
  try {
    await scanner.ack(record);
  } on BlackSheepException {
    // Not acknowledged: the next sync delivers it again.
  }
}
```

## Connection state in the UI

Drive the UI from `scanner.stateChanges`, starting from `scanner.state`:

| State | Show | Allow operations? |
|---|---|---|
| `ready` | Connected | Yes |
| `reconnecting` | "Reconnecting…" | No: they throw `NotConnectedException` |
| `disconnected` | Not connected, offer to connect again | No: the object is finished |

```dart
StreamBuilder<ScannerConnectionState>(
  stream: scanner.stateChanges,
  initialData: scanner.state,
  builder: (context, snapshot) => Text(snapshot.data!.name),
);
```

The package reconnects on its own after a dropped link and switches live tags
back on. After `ready` returns, run `syncTags()` again to pick up anything
missed while the link was down. Once a scanner is `disconnected`, drop it and
call `ble.connect()` for a new one.

## Handling errors

Catch `BlackSheepException` subtypes, most specific first. The README's
[Errors](../README.md#errors) table lists every type. In app terms:

| Situation | What to do |
|---|---|
| `BluetoothUnavailableException`, `BlePermissionException` | Tell the user what to switch on or allow. Do not retry in a loop. |
| `ScannerBusyException` | Wait a few seconds, then let the user retry. |
| `DownloadIncompleteException` | Records that were saved are safe. Let the user sync again. |
| `NotConnectedException` | Wait for `ready`, or connect again. |
| `ArgumentError` from `setName()` | Show the message; it is a bad name, not a scanner problem. |

```dart
try {
  final count = await scanner.syncTags(onRecord: saveScan);
  showMessage('Saved $count scans');
} on DownloadIncompleteException catch (exception) {
  showMessage('Got ${exception.received} of ${exception.expected}. Try again.');
} on ScannerBusyException {
  showMessage('The scanner is busy. Try again in a few seconds.');
} on BlackSheepException catch (exception) {
  showMessage(exception.message);
}
```

If `onRecord` throws (for example the database is full), `syncTags()` stops
and rethrows that error. The record that failed stays on the scanner.

## Finishing and app lifecycle

- **Call `scanner.disconnect()` when you are done.** The scanner talks to one
  phone at a time and is invisible to other phones while connected.
- Cancel your `liveTags` and `stateChanges` subscriptions when the service is
  disposed.
- The package does not set up background Bluetooth. Expect the link to drop
  while the app is in the background, and run `syncTags()` when it is back in
  the foreground and `ready`.

## Testing your app without a scanner

`BlackSheepBle(transport: ...)` takes any `BleTransport`. Write a small fake
for your app's tests that returns the bytes you need; the package's own
`test/fake_transport.dart` shows one. This lets you test your saving and
error handling without Bluetooth.

## What the package does not do

- Firmware update (OTA).
- Security: the scanner has no BLE authentication, so any phone in range can
  connect.
- Background Bluetooth setup.
- Confirming acknowledge and delete: the scanner reports success even if
  nothing matched. Use `readCounts()` if you need to check.

## Working with an AI assistant

[`llms.txt`](../llms.txt) is a short version of this guide written for AI
coding assistants: the rules, the API names and a few snippets. It ships with
the package, so an assistant working in your app can read it from the
package folder.

Add this to your app's `CLAUDE.md`, `AGENTS.md`, `.cursorrules` or similar:

```markdown
## Black Sheep scanner (black_sheep_ble)
Before writing code that uses `black_sheep_ble`, read `llms.txt` in that
package's folder. Find the folder in `.dart_tool/package_config.json` under
the entry named `black_sheep_ble` (`rootUri`). Follow its rules, especially:
save each scan before acknowledging it.
```

Tips:

- Ask the assistant to read `llms.txt` before it writes BLE code, not after.
- Review any code that calls `ack()`, `delete()`, `deleteAll()` or
  `factoryReset()` yourself. These are the calls that can lose data.
- Ask for a test with a fake `BleTransport` along with the feature.
