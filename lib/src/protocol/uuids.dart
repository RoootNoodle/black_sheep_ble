/// GATT UUIDs of the MIOT Scanner Service on the Black Sheep reader.
///
/// All characteristics share the base `f5a0XXXX-7c10-4b2e-8a40-000000000001`;
/// only `XXXX` changes. Values are lower-case, full 128-bit strings.
abstract final class BlackSheepUuids {
  static const service = 'f5a00000-7c10-4b2e-8a40-000000000001';

  static const tagEvent = 'f5a00001-7c10-4b2e-8a40-000000000001';
  static const getAllTags = 'f5a00002-7c10-4b2e-8a40-000000000001';
  static const getUnsyncedTags = 'f5a00003-7c10-4b2e-8a40-000000000001';
  static const tagData = 'f5a00004-7c10-4b2e-8a40-000000000001';
  static const tagCount = 'f5a00005-7c10-4b2e-8a40-000000000001';
  static const tagSyncAck = 'f5a00006-7c10-4b2e-8a40-000000000001';
  static const getSyncedTags = 'f5a00007-7c10-4b2e-8a40-000000000001';
  static const deleteTag = 'f5a00008-7c10-4b2e-8a40-000000000001';
  static const deleteAllTags = 'f5a00009-7c10-4b2e-8a40-000000000001';
  static const setClock = 'f5a0000a-7c10-4b2e-8a40-000000000001';
  static const scannerName = 'f5a0000b-7c10-4b2e-8a40-000000000001';
  static const scannerId = 'f5a0000c-7c10-4b2e-8a40-000000000001';
  static const factoryReset = 'f5a0000d-7c10-4b2e-8a40-000000000001';
  static const firmwareVersion = 'f5a0000e-7c10-4b2e-8a40-000000000001';
}
