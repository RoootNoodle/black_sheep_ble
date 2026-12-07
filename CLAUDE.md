# Project context
- Flutter package `black_sheep_ble`: a Bluetooth LE client for the MIOT Black Sheep RFID scanner.
- Used by other companies' apps, so the public API must stay small, stable and well documented.
- BLE library: `universal_ble` (BSD-3). Do not add `flutter_blue_plus`: its license requires a paid
  commercial license for for-profit companies.
- Platforms: Android, iOS, macOS, Windows, Linux and web. Every change must work on all of them.
- Scanner firmware: the `MIOT_Black_Sheep` repository (ESP-IDF). Its `components/ble_manager/README.md`
  is the source of truth for the protocol; `doc/protocol.md` here is a copy for app developers.
- Supported firmware versions are listed in the README compatibility table.

# Commands: inspect only
I run every command that builds, fetches packages, generates files or changes files. You may only
run read-only commands.

Allowed (read-only):
- `flutter --version`, `dart --version`
- `git status`, `git diff`, `git log`, `git show`
- Reading existing output (`.dart_tool/`, `build/`, test or analyzer output I paste)

Never run:
- `flutter pub get`, `pub upgrade`, `pub add`, `pub remove`, or anything that edits `pubspec.yaml`
  dependencies or `pubspec.lock`
- `flutter analyze`, `flutter test`, `flutter build`, `flutter run`, `flutter create`, `dart format`,
  `dart fix`
- Any git command that changes history or the working tree (`commit`, `checkout`, `reset`, `rebase`,
  `push`, `tag`, `stash`), unless I ask for it in that message

When a command is needed, tell me the exact command and why, then wait.

# Workflow (applies to every task that changes code)

## Phase 1: Plan
- Before writing any code, read the relevant files and propose a solution.
- If there is more than one reasonable approach, present 2–3 options with short pros/cons.
- Do NOT make design decisions on my behalf: public API shape and naming, new dependencies,
  exception types, default timeouts, behaviour changes visible to apps. Ask me instead.
- Ask all your questions together in one message.
- For trivial changes, state the plan in one sentence instead of presenting options.
- Say whether the task looks routine, or large or tricky.
- Say whether the change is breaking for apps (see Versioning).
- List the docs you will create or update.
- Stop and wait for me to choose an option before implementing.

## Phase 2: Implement for review
- Implement only the option I chose. Stay within its scope.
- List unrelated bugs or improvements in the summary; don't fix them.
- If the chosen plan turns out not to work, stop and explain.
- Add or update tests and docs in the same change as the code.
- Add short review comments explaining what was done and why, prefixed with `// REVIEW:`
  (`# REVIEW:` in YAML). One line each where possible.
- Finish with a brief summary, the commands I should run (`flutter analyze`, `flutter test`,
  `flutter run` in `example/`), and what to look for. Then wait for my review.

## Phase 3: Cleanup (only after I confirm)
- When I say the code is approved, remove all `REVIEW:` comments.
- Keep doc comments and pre-existing comments. Don't change logic.
- Search the changed files for leftover `REVIEW:` markers to confirm none remain.
- Check that the docs still match the final code.
- Show me the final diff.

# Architecture rules
The layers are described in `doc/design.md`. Keep them separate:

| Layer | Path | Rule |
|---|---|---|
| Protocol | `lib/src/protocol/` | Pure Dart. No Flutter or BLE imports. Encoding and decoding only. |
| Transport | `lib/src/transport/` | The only code that imports `universal_ble`. All platform workarounds live here. |
| Session | `lib/src/black_sheep_scanner.dart` | Protocol rules (clock, download completion, ACK order, reconnect). Must not check the platform. |
| Entry | `lib/src/black_sheep_ble.dart` | Adapter state, permissions, scanning, connect. |
| Public API | `lib/black_sheep_ble.dart` | The only file apps import. Export new types explicitly with `show`. |

- Everything under `lib/src/` is private to the package unless it is exported from the barrel file.
- Every GATT operation of a connection goes through its `SerialQueue`. Never call the transport directly
  from a public method.
- Discover characteristics by UUID; never assume handles. UUIDs are full 128-bit lower-case strings, kept
  in `BlackSheepUuids`.
- An optional characteristic that is missing makes its method throw `UnsupportedScannerException`.
  It must not break `connect()`.
- Data safety comes first: never ACK a record before the app has saved it, and never delete without
  an explicit app call.
- Firmware update (OTA) is out of scope until I decide otherwise.

# Public API rules
- Keep it small. Add something public only when an app needs it, and ask me first.
- Name things after what the scanner does for the app (`syncTags`, `liveTags`), not after GATT
  characteristics.
- Methods that talk to the scanner return `Future`s; ongoing data is a `Stream`.
- Failures throw a `BlackSheepException` subclass; bad arguments throw `ArgumentError`.
  Never leak `universal_ble` or `PlatformException` types to apps: map them in `error_mapping.dart`.
- Timeouts and retry counts are `ConnectOptions` fields with documented defaults, not magic numbers.
- Every public member has a short `///` doc comment that says what it does, what it throws, and any
  scanner behaviour the app must know (e.g. "the scanner reports success even if nothing matched").

# Dart style
- Follow Effective Dart and `analysis_options.yaml`; code must pass `flutter analyze` with no issues.
- `snake_case` files, `UpperCamelCase` types, `lowerCamelCase` members. Private members start with `_`.
- Use `final` and `const` wherever possible. Prefer immutable value types with `==` and `hashCode`.
- No `dart:io` in `lib/`: it breaks web. Check the platform with `kIsWeb` and `defaultTargetPlatform`,
  in the transport layer only.
- Use `BigInt` for 64-bit values from the scanner. `ByteData.getUint64` and large `int`s break on web.
- All multi-byte values on the wire are little-endian; always pass `Endian.little`.
- No `print`. Log with `dart:developer` `log(..., name: 'black_sheep_ble')`, and only for
  events an app developer would want while debugging.
- Wrap futures you deliberately don't await in `unawaited()`.
- Cancel every `StreamSubscription` and `Timer`, and close every `StreamController` you create,
  when the connection closes.
- Comments are short and rare. Only comment non-obvious logic or scanner behaviour that isn't visible
  in the code. A one-line pointer to a doc is fine (`// See doc/design.md, "Download completion".`).

# Tests
- Every behaviour change gets a test in the same change.
- Protocol code is tested against the worked examples in the firmware docs and `doc/protocol.md`.
- Session logic is tested with `test/fake_transport.dart`. When the firmware changes behaviour, update
  the fake to match it first.
- Tests must not depend on real Bluetooth, and must not be timing-flaky: use short configurable
  timeouts and wait comfortably longer than them.

# Documentation
| File | Contents | Update when |
|---|---|---|
| `README.md` | Install, platform setup, usage, errors, limits, compatibility table | Public API, setup or supported firmware changes |
| `CHANGELOG.md` | One section per version | Every change apps can notice |
| `doc/protocol.md` | GATT table, byte layouts, worked examples | The firmware protocol changes |
| `doc/design.md` | Layers, queue, download completion, connection state machine, platform workarounds | Internal behaviour changes |
| `example/` | A working app using the main features | New public features |

- Write for a developer new to the project. Explain *why* as well as *what*. Be concise: short
  paragraphs and tables.
- Reference code by file and class or method name instead of pasting large blocks.
- Use Mermaid diagrams where they help (`flowchart`, `sequenceDiagram`, `stateDiagram-v2`).
- State machines need: every state, a transition table (from, to, trigger, guard, side effects), a
  diagram, how invalid transitions are handled, and where the state is stored.
- Byte formats need: a layout table (offset, length, type, endianness, meaning), validation rules,
  and one example decoded step by step.
- Don't restructure, rename or delete existing doc pages without asking.

# Versioning and releases
- Semantic versioning. Before 1.0.0, a breaking change bumps the minor version (0.1 → 0.2).
- Breaking means an app has to change code or gets different behaviour: removed or renamed API,
  new required parameters, changed defaults, different exceptions.
- A release updates `pubspec.yaml` `version`, `CHANGELOG.md`, and the README compatibility table,
  then I tag it `vX.Y.Z` on `master`. Apps depend on the tag.
- Protocol changes start in the firmware repository. Support for new firmware must keep working with
  the older firmware in the compatibility table, or the table must say otherwise.

# Files you must not edit
- `pubspec.lock`, `.dart_tool/`, `build/`, and generated platform folders in `example/`
  (`android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/`) unless I ask.
- Dependencies in `pubspec.yaml`: propose changes, don't make them.

# Security
- The scanner has no BLE authentication yet (see the firmware's `docs/BLE_AUTH.md` proposal). Don't
  add security claims to the docs.
- No credentials, keys or certificates in the repository.
