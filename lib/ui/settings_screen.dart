import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/store.dart';
import 'ai_engine_widgets.dart';
import 'common.dart';
import 'shell_actions.dart';

/// AI engine, school name and backup.
///
/// [standalone] is true when opened as its own page (on phones) rather than
/// as a tab of the main window.
class SettingsScreen extends StatefulWidget {
  final bool standalone;
  const SettingsScreen({super.key, this.standalone = false});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final AppStore store = context.read<AppStore>();
  late final schoolCtrl = TextEditingController(text: store.settings.schoolName);

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final s = store.settings;
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        automaticallyImplyLeading: widget.standalone,
        actions: widget.standalone ? null : shellActions(context),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const AiEngineSettings(),
          const Divider(height: 32),
          Text('School', style: t.textTheme.titleMedium),
          TextField(
            controller: schoolCtrl,
            decoration: const InputDecoration(labelText: 'School name (printed on papers and reports)'),
            onChanged: (v) {
              s.schoolName = v.trim();
              store.saveSettings();
            },
          ),
          const Divider(height: 32),
          Text('Data', style: t.textTheme.titleMedium),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.folder_outlined),
            title: const Text('Data folder'),
            subtitle: SelectableText(store.root.path),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.backup_outlined),
            title: const Text('Back up all data'),
            subtitle: const Text('Saves classes, attendance, exams and marks as one file (photos not included).'),
            onTap: () async {
              await store.saveNow();
              if (!context.mounted) return;
              await saveOrShare(context, Uint8List.fromList(utf8.encode(store.db.encode())),
                  'teachers_aid_backup_${todayIso()}.json', mimeType: 'application/json');
            },
          ),
        ],
      ),
    );
  }
}
