import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/sync/sync_manager.dart';
import 'settings_screen.dart';
import 'sync_screen.dart';

/// App-bar actions shown on phones to reach Devices and Settings.
List<Widget> shellActions(BuildContext context) {
  final wide = MediaQuery.sizeOf(context).width >= 760;
  if (wide) return const [];
  final sync = context.watch<SyncManager>();
  return [
    IconButton(
      tooltip: 'Devices & sync',
      icon: Badge(
        isLabelVisible: sync.peers.isNotEmpty,
        label: Text('${sync.peers.length}'),
        child: const Icon(Icons.devices_outlined),
      ),
      onPressed: () => Navigator.push(context,
          MaterialPageRoute(builder: (_) => const Scaffold(body: SyncScreen(standalone: true)))),
    ),
    IconButton(
      tooltip: 'Settings',
      icon: const Icon(Icons.settings_outlined),
      onPressed: () => Navigator.push(context,
          MaterialPageRoute(builder: (_) => const Scaffold(body: SettingsScreen(standalone: true)))),
    ),
  ];
}
