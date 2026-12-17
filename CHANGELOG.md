# Changelog

## 0.1.2

- Docs: new app guide (`doc/app_guide.md`) on structuring an app around the
  package, and `llms.txt` with the same rules for AI coding assistants. No
  code changes.

## 0.1.1

- `liveTags` no longer emits a `NotConnectedException` when the app calls
  `disconnect()` while live tags are still being switched on. The stream now
  just closes.

## 0.1.0

First version, for scanner firmware 1.0.x.

- Find scanners (`scan`, `pickScanner` on web), Bluetooth state and permissions.
- Connect with automatic clock set, ID, firmware version and name.
- Live tags, `syncTags` (save then acknowledge), `downloadTags`, `ack`.
- `readCounts`, `delete`, `deleteAll`, `factoryReset`, rename, clock read/set.
- Background reconnect with state stream.
- Typed exceptions.
- Runs on Android, iOS, macOS, Windows, Linux and web via `universal_ble`.
