import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/store.dart';
import '../services/sync/lan_sync.dart';
import '../services/sync/sync_common.dart';
import '../services/sync/sync_manager.dart';
import 'common.dart';
import 'shell_actions.dart';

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

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final sync = context.watch<SyncManager>();
    final t = Theme.of(context);
    final port = sync.lan.port;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Devices & sync'),
        automaticallyImplyLeading: widget.standalone,
        actions: widget.standalone ? null : shellActions(context),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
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
                    onPressed: () async {
                      final v = await promptText(context, 'Enter the sync code from your other device',
                          initial: store.settings.syncCode, hint: '6 digits');
                      if (v == null || v.trim().length < 4) return;
                      store.settings.syncCode = v.trim();
                      await store.saveSettings();
                      await sync.restart();
                    },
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
          ),
          SwitchListTile(
            value: store.settings.autoSyncWifi,
            onChanged: (v) async {
              store.settings.autoSyncWifi = v;
              await store.saveSettings();
              await sync.restart();
            },
            secondary: const Icon(Icons.wifi),
            title: const Text('Wi-Fi sync'),
            subtitle: Text(sync.lan.running
                ? 'On · this device: ${addresses.isEmpty ? '…' : addresses.map((a) => '$a:$port').join(', ')}'
                : 'Off'),
          ),
          SwitchListTile(
            value: store.settings.bluetoothSync,
            onChanged: (v) async {
              store.settings.bluetoothSync = v;
              await store.saveSettings();
              await sync.restart();
            },
            secondary: const Icon(Icons.bluetooth),
            title: const Text('Bluetooth sync'),
            subtitle: Text([
              if (sync.ble.peripheralActive) 'visible',
              if (sync.ble.centralActive) 'scanning',
              if (!sync.ble.peripheralActive && !sync.ble.centralActive) 'not available / off',
            ].join(' · ')),
          ),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: const Text('This device\'s name'),
            subtitle: Text(store.settings.deviceName),
            onTap: () async {
              final v = await promptText(context, 'Device name', initial: store.settings.deviceName);
              if (v == null || v.trim().isEmpty) return;
              store.settings.deviceName = v.trim();
              await store.saveSettings();
              await sync.restart();
            },
          ),
          const Divider(),
          Row(children: [
            Expanded(child: Text('Devices found', style: t.textTheme.titleMedium)),
            TextButton.icon(
              onPressed: () async {
                final v = await promptText(context, 'Connect by address',
                    hint: 'e.g. 192.168.1.20:${port ?? syncPreferredPort}');
                if (v == null || v.trim().isEmpty) return;
                try {
                  await sync.addManual(v);
                } catch (e) {
                  if (context.mounted) showSnack(context, '$e');
                }
              },
              icon: const Icon(Icons.add_link),
              label: const Text('By address'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: sync.syncing ? null : () => sync.syncAll(),
              icon: sync.syncing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
              label: const Text('Sync now'),
            ),
          ]),
          if (sync.peers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Looking for devices with the same sync code…'),
            ),
          for (final p in sync.peers.values)
            ListTile(
              leading: Icon(p.transport == PeerTransport.wifi ? Icons.wifi : Icons.bluetooth),
              title: Text(p.name),
              subtitle: Text([
                p.status,
                if (p.host != null) '${p.host}:${p.port}',
                if (p.lastSync != null)
                  'last sync ${p.lastSync!.hour.toString().padLeft(2, '0')}:${p.lastSync!.minute.toString().padLeft(2, '0')}',
              ].join(' · ')),
              trailing: p.transport == PeerTransport.wifi
                  ? IconButton(icon: const Icon(Icons.sync), onPressed: () => sync.syncPeer(p))
                  : null,
            ),
          const Divider(),
          ExpansionTile(
            title: const Text('Activity'),
            children: [
              for (final l in sync.log.take(50))
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                    child: Text(l, style: t.textTheme.bodySmall),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
