// Linking devices: sync code, Wi-Fi / Bluetooth switches and devices found.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/store.dart';
import '../services/sync/lan_sync.dart';
import '../services/sync/sync_common.dart';
import '../services/sync/sync_manager.dart';
import 'common.dart';
import 'shell_actions.dart';

/// [standalone] is true when opened as its own page (on phones) rather than
/// as a tab of the main window.
class SyncScreen extends StatefulWidget {
  final bool standalone;
  const SyncScreen({super.key, this.standalone = false});
  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  List<String> addresses = [];

  @override
  void initState() {
    super.initState();
    LanSync.localAddresses().then((a) {
      if (mounted) setState(() => addresses = a);
    });
  }

  /// Saves the settings and restarts sync so that they take effect.
  Future<void> _applySettings(AppStore store, SyncManager sync) async {
    await store.saveSettings();
    await sync.restart();
  }

  Future<void> _changeCode(AppStore store, SyncManager sync) async {
    final v = await promptText(context, 'Enter the sync code from your other device',
        initial: store.settings.syncCode, hint: '6 digits');
    if (v == null || v.trim().length < 4) return;
    store.settings.syncCode = v.trim();
    await _applySettings(store, sync);
  }

  Future<void> _changeDeviceName(AppStore store, SyncManager sync) async {
    final v = await promptText(context, 'Device name', initial: store.settings.deviceName);
    if (v == null || v.trim().isEmpty) return;
    store.settings.deviceName = v.trim();
    await _applySettings(store, sync);
  }

  /// For networks that block automatic discovery.
  Future<void> _connectByAddress(SyncManager sync) async {
    final v = await promptText(context, 'Connect by address',
        hint: 'e.g. 192.168.1.20:${sync.lan.port ?? syncPreferredPort}');
    if (v == null || v.trim().isEmpty) return;
    try {
      await sync.addManual(v);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final sync = context.watch<SyncManager>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Devices & sync'),
        automaticallyImplyLeading: widget.standalone,
        actions: widget.standalone ? null : shellActions(context),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _codeCard(store, sync),
          SwitchListTile(
            value: store.settings.autoSyncWifi,
            onChanged: (v) {
              store.settings.autoSyncWifi = v;
              _applySettings(store, sync);
            },
            secondary: const Icon(Icons.wifi),
            title: const Text('Wi-Fi sync'),
            subtitle: Text(_wifiStatus(sync)),
          ),
          SwitchListTile(
            value: store.settings.bluetoothSync,
            onChanged: (v) {
              store.settings.bluetoothSync = v;
              _applySettings(store, sync);
            },
            secondary: const Icon(Icons.bluetooth),
            title: const Text('Bluetooth sync'),
            subtitle: Text(_bluetoothStatus(sync)),
          ),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: const Text('This device\'s name'),
            subtitle: Text(store.settings.deviceName),
            onTap: () => _changeDeviceName(store, sync),
          ),
          const Divider(),
          _devicesHeader(sync),
          if (sync.peers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Looking for devices with the same sync code…'),
            ),
          for (final p in sync.peers.values) _peerTile(sync, p),
          const Divider(),
          _activityLog(sync),
        ],
      ),
    );
  }

  Widget _codeCard(AppStore store, SyncManager sync) {
    final t = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Sync code', style: t.textTheme.titleSmall),
          const SizedBox(height: 4),
          Row(children: [
            SelectableText(store.settings.syncCode,
                style: t.textTheme.displaySmall?.copyWith(letterSpacing: 6)),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy),
              onPressed: () => Clipboard.setData(ClipboardData(text: store.settings.syncCode)),
            ),
            IconButton(
              tooltip: 'Change',
              icon: const Icon(Icons.edit),
              onPressed: () => _changeCode(store, sync),
            ),
          ]),
          Text(
            'Enter the same code on your phone, tablet and computers. Devices with the same code '
            'find each other automatically on the same Wi-Fi or over Bluetooth and keep attendance, '
            'classes, exams and marks in sync. Answer-sheet photos are copied over Wi-Fi.',
            style: t.textTheme.bodySmall,
          ),
        ]),
      ),
    );
  }

  /// Shows this device's addresses, for connecting to it by hand.
  String _wifiStatus(SyncManager sync) {
    if (!sync.lan.running) return 'Off';
    final here = addresses.isEmpty ? '…' : addresses.map((a) => '$a:${sync.lan.port}').join(', ');
    return 'On · this device: $here';
  }

  String _bluetoothStatus(SyncManager sync) {
    final active = [
      if (sync.ble.peripheralActive) 'visible',
      if (sync.ble.centralActive) 'scanning',
    ];
    return active.isEmpty ? 'not available / off' : active.join(' · ');
  }

  Widget _devicesHeader(SyncManager sync) => Row(children: [
        Expanded(child: Text('Devices found', style: Theme.of(context).textTheme.titleMedium)),
        TextButton.icon(
          onPressed: () => _connectByAddress(sync),
          icon: const Icon(Icons.add_link),
          label: const Text('By address'),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: sync.syncing ? null : () => sync.syncAll(),
          icon: sync.syncing ? buttonSpinner : const Icon(Icons.sync),
          label: const Text('Sync now'),
        ),
      ]);

  Widget _peerTile(SyncManager sync, Peer p) {
    final wifi = p.transport == PeerTransport.wifi;
    final last = p.lastSync;
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    return ListTile(
      leading: Icon(wifi ? Icons.wifi : Icons.bluetooth),
      title: Text(p.name),
      subtitle: Text([
        p.status,
        if (p.host != null) '${p.host}:${p.port}',
        if (last != null) 'last sync ${twoDigits(last.hour)}:${twoDigits(last.minute)}',
      ].join(' · ')),
      // Bluetooth devices are synced as soon as a scan finds them.
      trailing: wifi ? IconButton(icon: const Icon(Icons.sync), onPressed: () => sync.syncPeer(p)) : null,
    );
  }

  Widget _activityLog(SyncManager sync) => ExpansionTile(
        title: const Text('Activity'),
        children: [
          for (final line in sync.log.take(50))
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                child: Text(line, style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
        ],
      );
}
