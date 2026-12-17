/// State of the phone's Bluetooth adapter.
enum BluetoothState {
  unknown,
  resetting,
  unsupported,
  unauthorized,
  poweredOff,
  poweredOn
}

/// State of a [BlackSheepScanner] connection. See doc/design.md, "Connection state machine".
enum ScannerConnectionState {
  /// Opening the link and setting up (first connect only).
  connecting,

  /// Set up and usable.
  ready,

  /// The link dropped; retrying in the background. Operations throw
  /// [NotConnectedException] until it is [ready] again.
  reconnecting,

  /// Closed for good, by [BlackSheepScanner.disconnect], by a lost link with
  /// auto-reconnect off, or after the last reconnect attempt failed.
  disconnected,
}

/// A scanner found by [BlackSheepBle.scan] or [BlackSheepBle.pickScanner].
class DiscoveredScanner {
  const DiscoveredScanner(
      {required this.deviceId, required this.name, this.rssi});

  /// Platform device ID to pass to [BlackSheepBle.connect]. A MAC address on
  /// Android, a per-phone UUID on Apple platforms, a browser-issued ID on web.
  final String deviceId;

  /// Advertised name (user-settable on the scanner), or empty if not advertised.
  final String name;

  /// Signal strength in dBm, if the platform reports it.
  final int? rssi;

  @override
  String toString() => 'DiscoveredScanner($deviceId, "$name", rssi: $rssi)';
}

/// Called as download records arrive: [received] so far out of [expected].
typedef DownloadProgress = void Function(int received, int expected);

/// Settings for [BlackSheepBle.connect].
class ConnectOptions {
  const ConnectOptions({
    this.connectTimeout = const Duration(seconds: 20),
    this.operationTimeout = const Duration(seconds: 10),
    this.autoReconnect = true,
    this.reconnectDelay = const Duration(seconds: 10),
    this.maxReconnectAttempts,
    this.downloadIdleTimeout = const Duration(seconds: 10),
    this.setClockOnConnect = true,
  });

  /// Time allowed to open the link, per attempt.
  final Duration connectTimeout;

  /// Time allowed for each read, write or subscribe.
  final Duration operationTimeout;

  /// Reconnect in the background when the link drops unexpectedly.
  final bool autoReconnect;

  /// Wait between a lost link (or a failed attempt) and the next attempt.
  final Duration reconnectDelay;

  /// Give up after this many failed attempts in a row. `null` = never give up.
  final int? maxReconnectAttempts;

  /// A download fails with [DownloadIncompleteException] when no record
  /// arrives for this long before the expected count is reached.
  final Duration downloadIdleTimeout;

  /// Write the phone's time to the scanner on every (re)connect. Scans taken
  /// while the scanner clock is unset get a wrong timestamp.
  final bool setClockOnConnect;
}
