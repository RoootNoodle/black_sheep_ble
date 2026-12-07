# Black Sheep BLE protocol

What the scanner exposes over BLE, as used by this package. The source of
truth is the firmware repository (`components/ble_manager/README.md`); this
page is a copy of the parts an app developer needs. Firmware 1.0.x.

The phone is the GATT client (central), the scanner the server (peripheral).
Each characteristic is one operation; there is no command channel.

## Discovery

| Item | Value |
|---|---|
| Advertised name | `MIOT-Black-Sheep` by default; user-settable, 1–26 ASCII bytes |
| Service UUID | `f5a00000-7c10-4b2e-8a40-000000000001`, in the **scan response** |

Filter by the service UUID, not the name. Phones scan actively by default, so
they see the scan response.

## GATT table

Characteristic UUIDs are `f5a0XXXX-7c10-4b2e-8a40-000000000001`. Discover by
UUID; handles are not fixed. Writes are Write Requests (with response).

| XXXX | Name | Props | Payload | Package API |
|---|---|---|---|---|
| `000a` | `SET_CLOCK` | read, write | 4 B `uint32` LE, MIOT seconds | `connect`, `syncClock`, `readClock` |
| `0001` | `TAG_EVENT` | notify | 14 B tag record | `liveTags` |
| `0002` | `GET_ALL_TAGS` | write | ≥ 1 B, ignored (`01`) | `downloadTags(TagFilter.all)` |
| `0003` | `GET_UNSYNCED_TAGS` | write | ≥ 1 B, ignored | `downloadTags(unsynced)`, `syncTags` |
| `0007` | `GET_SYNCED_TAGS` | write | ≥ 1 B, ignored | `downloadTags(synced)` |
| `0004` | `TAG_DATA` | notify | 14 B tag record | download results |
| `0005` | `TAG_COUNT` | read | 12 B, 3 × `uint32` LE | `readCounts` |
| `0006` | `TAG_SYNC_ACK` | write | 14 B tag record | `ack`, `syncTags` |
| `0008` | `DELETE_TAG` | write | 14 B tag record | `delete` |
| `0009` | `DELETE_ALL_TAGS` | write | ≥ 1 B, ignored | `deleteAll` |
| `000b` | `SCANNER_NAME` | read, write | ASCII, ≤ 26 B; empty = default | `name`, `setName`, `resetName` |
| `000c` | `SCANNER_ID` | read | 16 B raw | `id` |
| `000d` | `FACTORY_RESET` | write | exactly ASCII `delete` | `factoryReset` |
| `000e` | `FW_VERSION` | read | ASCII, e.g. `1.0.1` | `firmwareVersion` |
| `000f`, `0010` | `OTA_CONTROL`, `OTA_DATA` | | firmware update | not supported |

No characteristic needs pairing or encryption.

## Tag record (14 bytes)

Used by `TAG_EVENT`, `TAG_DATA`, `TAG_SYNC_ACK` and `DELETE_TAG`. Little-endian, packed.

| Offset | Len | Type | Field | Meaning |
|---|---|---|---|---|
| 0 | 4 | `uint32` | `timestamp` | Seconds since 2026-01-01 00:00:00 UTC |
| 4 | 8 | `uint64` | `tag_id` | RFID number |
| 12 | 1 | `uint8` | `sent` | 0 = not acknowledged, 1 = acknowledged. Live events always 0. |
| 13 | 1 | `uint8` | `type` | 0 unknown, 1 RFID, 2 simulator. Downloaded records always 0. |

For ACK and delete the scanner only matches on `tag_id` + `timestamp`.

**Worked example**: `08 b5 60 00 15 2d 87 b8 1f 7d 03 00 00 01`

| Bytes | As LE | Value |
|---|---|---|
| `08 b5 60 00` | `0x0060B508` = 6 337 800 | 73 days + 30 600 s after the epoch = 2026-03-15 08:30:00 UTC |
| `15 2d 87 b8 1f 7d 03 00` | `0x00037D1FB8872D15` | tag 982000123456789 |
| `00` | 0 | not acknowledged |
| `01` | 1 | RFID |

The package reads `tag_id` as two `uint32` halves into a `BigInt`, because
`ByteData.getUint64` is not available on web and web integers lose precision
above 2^53.

## TAG_COUNT (12 bytes)

| Offset | Type | Meaning |
|---|---|---|
| 0 | `uint32` LE | All stored scans (deleted not counted) |
| 4 | `uint32` LE | Unsynced |
| 8 | `uint32` LE | Synced |

Example: `78 00 00 00 14 00 00 00 64 00 00 00` → 120 all, 20 unsynced, 100 synced.

## Clock

```
miot_seconds = unix_seconds_utc − 1767225600
```

| Item | Detail |
|---|---|
| Unit | Seconds, UTC |
| Range | 0 … 4 294 967 295 (2026-01-01 … 2162-02-07 06:28:15 UTC) |
| Write | Exactly 4 bytes, else ATT `0x0D` |
| Read | 0 means never set |

Example: 2026-03-15 08:30:00 UTC = Unix 1773563400 → 6 337 800 → write `08 b5 60 00`.

## SCANNER_ID (16 bytes)

The eFuse unique ID, or, when that is blank, 10 zero bytes followed by the
Bluetooth MAC. Treat it as opaque. `ScannerId.toString()` formats the bytes
in order as `8-4-4-4-12` hex (no byte swapping), e.g.
`00000000-0000-0000-0000-aabbccddeeff`.

## ATT errors

| Code | When |
|---|---|
| `0x0D` | Wrong payload length |
| `0x0E` | Download already running, not connected, clock set failed, firmware update running, other internal failure |
| `0x13` | `FACTORY_RESET` payload is not exactly `delete` |

`TAG_SYNC_ACK`, `DELETE_TAG` and `DELETE_ALL_TAGS` always succeed, even if
nothing matched or the storage update failed.

## Downloads

1. Subscribe to `TAG_DATA` first: the scanner sends without checking.
2. Read `TAG_COUNT` for the expected number.
3. Write `01` to a `GET_*` characteristic. The write returns at once.
4. The scanner snapshots matching records and sends one notification each.
5. There is no end marker. Scans stored after the snapshot come on `TAG_EVENT`.

How the package decides a download is finished: [design.md](design.md#download-completion).

## Connection

The scanner serves one phone at a time: it stops advertising when connected
and restarts on disconnect. It asks for a 517-byte MTU, 251-byte data length
and 2M PHY on connect; the phone may refuse, which only costs speed.
