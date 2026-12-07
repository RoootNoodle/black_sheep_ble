# black_sheep_ble example

A small app that finds a Black Sheep scanner, connects, shows live tags, and
runs sync, download, rename, delete all and factory reset.

## First run

Only `lib/` and `pubspec.yaml` are committed at first. Generate the platform
folders once (existing files are kept):

```sh
cd example
flutter create . --platforms=android,ios,macos,windows,linux,web --project-name black_sheep_ble_example
```

Then add the Bluetooth permissions from the package README, "Platform setup",
to the generated Android manifest, iOS/macOS `Info.plist` and macOS
entitlements, and run:

```sh
flutter run            # pick a device
flutter run -d chrome  # web: uses the browser's device chooser
```

## What to look at

| Code | Shows |
|---|---|
| `_FindScannerPageState._startScan` | Permissions, scanning on native, `pickScanner()` on web |
| `_ScannerPageState._onLiveTag` | Saving a live scan, then acknowledging it |
| `_ScannerPageState._sync` | `syncTags` with progress |
| `_ScannerPageState._run` | Handling `BlackSheepException` and `DownloadIncompleteException` |
| `StreamBuilder` on `stateChanges` | Disabling buttons while reconnecting |
