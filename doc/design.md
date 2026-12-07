# Design

How `black_sheep_ble` works inside, for whoever maintains it. For the wire
format see [protocol.md](protocol.md).

## Layers

```mermaid
flowchart TD
    App[App code] --> BSB[BlackSheepBle<br/>scan, permissions, connect]
    App --> SC[BlackSheepScanner<br/>live tags, sync, download, settings]
    BSB --> SC
    SC --> Q[SerialQueue]
    SC --> P[protocol/<br/>TagRecord, TagCounts, MiotClock, ScannerId, ScannerName]
    Q --> T[BleTransport interface]
    BSB --> T
    T --> UBT[UniversalBleTransport]
    UBT --> UB[(universal_ble plugin)]
```

| Layer | Files | Responsibility |
|---|---|---|
| Protocol | `lib/src/protocol/` | Pure Dart byte encoding and decoding. No BLE. Unit-tested against the firmware's worked examples. |
| Transport | `lib/src/transport/` | The only code that touches a BLE library. `BleTransport` is the contract; `UniversalBleTransport` implements it and holds all platform workarounds. |
| Session | `black_sheep_scanner.dart` | Protocol rules: clock on connect, subscribe-before-download, download completion, ACK ordering, reconnect. Platform-independent, so it is tested with a fake transport (`test/fake_transport.dart`). |
| Entry | `black_sheep_ble.dart` | Adapter state, permissions, scanning, `connect`. |
| Errors | `errors.dart`, `error_mapping.dart` | Public exception types; mapping from `BleTransportException`. |

**Why a transport interface:** the session logic can be tested without a
phone, and the BLE library can be swapped (for example back to
`flutter_blue_plus`) without changing the public API.

## Operation queue

`SerialQueue` (`lib/src/serial_queue.dart`) runs every read, write and
subscribe of one connection one at a time, in call order. `universal_ble`
queues per device on Android, Linux and web, but runs commands in parallel on
Apple platforms and Windows; serialising ourselves gives the same behaviour
everywhere. A failed operation does not block the queue.

A download does **not** hold the queue: only its `TAG_COUNT` read and trigger
write go through it, so `ack()` writes can run while records are arriving.

## Download completion

**Problem.** After a `GET_*` write the scanner sends records as notifications
but never says "done". It can also stop early without telling the phone
(notify failure on the scanner, or storage error).

**Approach** (`_downloadBody` and `_DownloadSession` in
`black_sheep_scanner.dart`):

1. Claim the per-connection busy flag synchronously (a second download throws
   `ScannerBusyException`).
2. Read `TAG_COUNT`; `expected` = the count for the filter. If 0, finish
   without writing the trigger.
3. Register the session (so `TAG_DATA` notifications reach it), then write the
   trigger. An ATT error on that write means the scanner is busy →
   `ScannerBusyException`.
4. Each record resets a timer:
   - fewer than `expected` received → wait up to `idleTimeout` (default 10 s)
     for the next one, else fail with `DownloadIncompleteException`;
   - `expected` reached → wait a 300 ms **settle time**, then finish.
5. Link loss fails the session with `NotConnectedException`.

```mermaid
flowchart TD
    A[read TAG_COUNT] --> B{expected = 0?}
    B -- yes --> Done[finish, no trigger]
    B -- no --> C[write GET_*]
    C -- ATT error --> Busy[ScannerBusyException]
    C -- ok --> W{received >= expected?}
    W -- no --> I[wait idleTimeout]
    I -- record --> W
    I -- silence --> Inc[DownloadIncompleteException]
    W -- yes --> S[wait 300 ms settle]
    S -- record --> W
    S -- silence --> Done2[finish]
```

**Why the settle time:** a scan stored between our `TAG_COUNT` read and the
scanner's snapshot makes the dump one record longer than `expected`. Finishing
immediately at `expected` would drop it from this download. It is not lost
(it stays unsynced), but the short wait catches it.

**Why not only an idle timeout** (what a naive client does): a live scan
during a dump can pause `TAG_DATA` for up to about 0.5 s while the scanner
retries its notification, which a short idle timeout would mistake for the
end. Gating on the count lets the idle timeout be long without slowing down
normal downloads.

**Records are buffered.** The session's stream is single-subscription, so
records that arrive while `syncTags` is still saving the previous one are
queued, and the idle timer measures arrivals, not processing.

**Limits.** If storage changes in a way that lowers the dump below `expected`
(not possible from a single phone today), the download ends with
`DownloadIncompleteException` after the idle timeout. An abandoned download
keeps running on the scanner; its records are dropped by the package
(`_onTagData` with no session) and the next `GET_*` may be refused until it
ends.

## ACK ordering in `syncTags`

`syncTags` consumes the download with `await for`: `onRecord(record)` must
complete before `ack(record)` is written, and the next record is only handled
after that. A crash or exception between saving and acknowledging means the
record is delivered again next time (at-least-once), never lost. Apps should
treat `tagId` + `timestamp` as a key to de-duplicate.

## Connection state machine

State lives in `BlackSheepScanner._state`, plus `_closed` (set once, never
cleared) and `_failedReconnects`.

| State | Meaning |
|---|---|
| `connecting` | First `connect()`: opening the link and running setup. The object is not returned to the app yet. |
| `ready` | Set up. Operations allowed. |
| `reconnecting` | Link lost; retry timer running or an attempt in progress. Operations throw `NotConnectedException`. |
| `disconnected` | Closed for good. Streams closed. |

| From | To | Trigger | Guard | Side effects |
|---|---|---|---|---|
| `connecting` | `ready` | setup finished | not closed | `stateChanges` emits |
| `connecting` | (object discarded) | link or setup error | | transport disconnected, streams closed, error thrown from `connect()` |
| `ready` | `reconnecting` | link reports down | `autoReconnect` | running download fails; reconnect timer started |
| `ready` | `disconnected` | link reports down | `!autoReconnect` | running download fails; streams closed |
| `reconnecting` | `ready` | attempt succeeded | not closed | clock set again, `TAG_DATA` and (if listened) `TAG_EVENT` re-subscribed; `_failedReconnects = 0` |
| `reconnecting` | `reconnecting` | attempt failed | below `maxReconnectAttempts` | `_failedReconnects++`, timer restarted |
| `reconnecting` | `disconnected` | attempt failed | reached `maxReconnectAttempts` | streams closed |
| any | `disconnected` | `disconnect()` | not already closed | timer cancelled, download fails, link closed, streams closed |

```mermaid
stateDiagram-v2
    [*] --> connecting: BlackSheepBle.connect()
    connecting --> ready: setup ok
    connecting --> [*]: error (thrown to caller)
    ready --> reconnecting: link lost [autoReconnect]
    ready --> disconnected: link lost [!autoReconnect]
    reconnecting --> ready: attempt ok
    reconnecting --> reconnecting: attempt failed [attempts left]
    reconnecting --> disconnected: attempt failed [no attempts left]
    ready --> disconnected: disconnect()
    reconnecting --> disconnected: disconnect()
    disconnected --> [*]
```

**Ignored events.** Link-up events, and link-down events outside `ready`, are
ignored: during setup a dropped link makes the next GATT operation fail, which
the setup or reconnect attempt already handles. `disconnect()` on a closed
object does nothing. If `disconnect()` is called while a reconnect attempt is
mid-setup, that attempt sees `_closed`, closes the link and stops.

## Platform workarounds (UniversalBleTransport)

Carried over from MIOT's `scanner_app`, where they were found with real phones.

| Workaround | Platform | Why |
|---|---|---|
| Up to 3 connect attempts, 2 s apart (not on timeout or permission errors) | Android | First connect to an ESP32 often fails with GATT 133. |
| Request MTU 247 250 ms after connecting, ignore failure | Android | Requesting during connect is a common GATT 133 cause. Tag data fits the default MTU anyway. |
| `legacy: true` scan | Android | The scanner uses BLE 4.x advertising; otherwise only extended ads are scanned. |
| At most 4 scan starts per 30 s | Android | Android blocks apps that start more than 5 scans in 30 s. |
| `optionalServices` with the service UUID | Web | The browser only allows access to services listed up front. |

The ATT error code is read from `UniversalBleException.details` when it is an
int. `universal_ble` does not document its exact shape per platform, so
`ScannerOperationException.attErrorCode` may be `null`.

## Live notifications

`liveTags` is a broadcast stream. Its first listener enables `TAG_EVENT`
notifications and its last cancel disables them (`_onLiveListen`,
`_onLiveCancel`); `_liveNotifyOn` tracks what was requested. On reconnect,
`_establish` re-enables them if anyone is listening.
