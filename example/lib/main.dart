import 'dart:async';

import 'package:black_sheep_ble/black_sheep_ble.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

final ble = BlackSheepBle();

void main() => runApp(
    const MaterialApp(title: 'Black Sheep BLE', home: FindScannerPage()));

/// Lists nearby scanners (or opens the browser chooser on web).
class FindScannerPage extends StatefulWidget {
  const FindScannerPage({super.key});

  @override
  State<FindScannerPage> createState() => _FindScannerPageState();
}

class _FindScannerPageState extends State<FindScannerPage> {
  final _found = <String, DiscoveredScanner>{};
  StreamSubscription<DiscoveredScanner>? _scan;
  bool _connecting = false;

  bool get _scanning => _scan != null;

  @override
  void dispose() {
    unawaited(_scan?.cancel());
    super.dispose();
  }

  Future<void> _startScan() async {
    try {
      if (!await ble.hasPermissions()) await ble.requestPermissions();
    } on BlackSheepException catch (e) {
      _show(e.message);
      return;
    }
    if (kIsWeb) {
      try {
        await _connect(await ble.pickScanner());
      } on BlackSheepException catch (e) {
        _show(e.message);
      }
      return;
    }
    setState(() {
      _found.clear();
      _scan = ble.scan(timeout: const Duration(seconds: 15)).listen(
            (s) => setState(() => _found[s.deviceId] = s),
            onError: (Object e) => _show('$e'),
            onDone: () => setState(() => _scan = null),
          );
    });
  }

  Future<void> _stopScan() async {
    await _scan?.cancel();
    setState(() => _scan = null);
  }

  Future<void> _connect(DiscoveredScanner found) async {
    await _stopScan();
    setState(() => _connecting = true);
    try {
      final scanner = await ble.connect(found.deviceId);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ScannerPage(scanner: scanner)));
      await scanner.disconnect();
    } on BlackSheepException catch (e) {
      _show(e.message);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scanners = _found.values.toList()
      ..sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Find a scanner'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(24),
          child: StreamBuilder<BluetoothState>(
            stream: ble.bluetoothState,
            builder: (_, snap) => Text('Bluetooth: ${snap.data?.name ?? '…'}'),
          ),
        ),
      ),
      body: _connecting
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                for (final s in scanners)
                  ListTile(
                    leading: const Icon(Icons.nfc),
                    title: Text(s.name.isEmpty ? '(no name)' : s.name),
                    subtitle: Text(s.deviceId),
                    trailing: Text(s.rssi == null ? '' : '${s.rssi} dBm'),
                    onTap: () => _connect(s),
                  ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _connecting ? null : (_scanning ? _stopScan : _startScan),
        icon: Icon(_scanning ? Icons.stop : Icons.search),
        label: Text(kIsWeb ? 'Choose scanner' : (_scanning ? 'Stop' : 'Scan')),
      ),
    );
  }
}

/// One connected scanner: info, live tags and the main operations.
class ScannerPage extends StatefulWidget {
  const ScannerPage({super.key, required this.scanner});

  final BlackSheepScanner scanner;

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<ScannerPage> {
  BlackSheepScanner get _scanner => widget.scanner;

  /// Stand-in for the app's database.
  final _saved = <TagRecord>[];
  TagCounts? _counts;
  String? _busy;
  StreamSubscription<TagRecord>? _live;

  @override
  void initState() {
    super.initState();
    _live = _scanner.liveTags
        .listen(_onLiveTag, onError: (Object e) => _show('$e'));
    unawaited(_refreshCounts());
  }

  @override
  void dispose() {
    unawaited(_live?.cancel());
    super.dispose();
  }

  // A live scan is already stored on the scanner: save it, then ack it.
  Future<void> _onLiveTag(TagRecord record) async {
    setState(() => _saved.insert(0, record));
    try {
      await _scanner.ack(record);
    } on BlackSheepException catch (_) {
      // Not acked: the next sync downloads it again.
    }
    await _refreshCounts();
  }

  Future<void> _refreshCounts() async {
    try {
      final counts = await _scanner.readCounts();
      if (mounted) setState(() => _counts = counts);
    } on BlackSheepException catch (_) {}
  }

  Future<void> _run(String label, Future<String?> Function() action) async {
    setState(() => _busy = label);
    try {
      final message = await action();
      if (message != null) _show(message);
    } on DownloadIncompleteException catch (e) {
      _show('$label stopped early: ${e.received} of ${e.expected}');
    } on BlackSheepException catch (e) {
      _show('$label failed: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = null);
      await _refreshCounts();
    }
  }

  Future<String?> _sync() async {
    final n = await _scanner.syncTags(
      onRecord: (r) => setState(() => _saved.insert(0, r)),
      onProgress: (got, of) => setState(() => _busy = 'Syncing $got / $of'),
    );
    return 'Synced $n tags';
  }

  Future<String?> _downloadAll() async {
    final all = await _scanner.downloadTags(TagFilter.all);
    return 'Scanner holds ${all.length} tags (not acknowledged)';
  }

  Future<String?> _rename() async {
    final controller = TextEditingController(text: _scanner.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename scanner'),
        content:
            TextField(controller: controller, maxLength: ScannerName.maxLength),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Save')),
        ],
      ),
    );
    if (name == null) return null;
    try {
      return 'Name is now "${await _scanner.setName(name)}"';
    } on ArgumentError catch (e) {
      return '${e.message}';
    }
  }

  Future<bool> _confirm(String question) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          content: Text(question),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Yes')),
          ],
        ),
      ) ??
      false;

  Future<String?> _deleteAll() async {
    if (!await _confirm('Delete every stored tag on the scanner?')) return null;
    await _scanner.deleteAll();
    return 'All tags deleted';
  }

  Future<String?> _factoryReset() async {
    if (!await _confirm(
        'Erase all scan data, including deleted history? This cannot be undone.')) {
      return null;
    }
    await _scanner.factoryReset();
    return 'Scanner reset';
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _counts;
    return StreamBuilder<ScannerConnectionState>(
      stream: _scanner.stateChanges,
      initialData: _scanner.state,
      builder: (context, snap) {
        final state = snap.data ?? _scanner.state;
        final ready = state == ScannerConnectionState.ready && _busy == null;
        return Scaffold(
          appBar: AppBar(title: Text(_scanner.name)),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                title: Text(
                    'State: ${state.name}${_busy == null ? '' : ' · $_busy'}'),
                subtitle: Text('ID ${_scanner.id ?? '-'}\n'
                    'Firmware ${_scanner.firmwareVersion ?? '-'}\n'
                    'Stored: ${c == null ? '-' : '${c.all} (${c.unsynced} unsynced)'}'),
                isThreeLine: true,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton(
                      onPressed: ready ? () => _run('Sync', _sync) : null,
                      child: const Text('Sync unsynced')),
                  OutlinedButton(
                      onPressed:
                          ready ? () => _run('Download', _downloadAll) : null,
                      child: const Text('Download all')),
                  OutlinedButton(
                      onPressed: ready ? () => _run('Rename', _rename) : null,
                      child: const Text('Rename')),
                  OutlinedButton(
                      onPressed:
                          ready ? () => _run('Delete all', _deleteAll) : null,
                      child: const Text('Delete all')),
                  OutlinedButton(
                      onPressed: ready
                          ? () => _run('Factory reset', _factoryReset)
                          : null,
                      child: const Text('Factory reset')),
                ],
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('Saved on this phone (${_saved.length})',
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: _saved.length,
                  itemBuilder: (_, i) {
                    final r = _saved[i];
                    return ListTile(
                      dense: true,
                      title: Text(r.tagIdPadded),
                      subtitle: Text(r.scannedAt.toLocal().toString()),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
