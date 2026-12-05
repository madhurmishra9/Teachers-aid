import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/claude_client.dart';
import '../services/store.dart';
import 'common.dart';
import 'shell_actions.dart';

class SettingsScreen extends StatefulWidget {
  final bool standalone;
  const SettingsScreen({super.key, this.standalone = false});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool showKey = false;
  late final AppStore store = context.read<AppStore>();
  late final keyCtrl = TextEditingController(text: store.settings.apiKey);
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
          Text('AI grading', style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: keyCtrl,
            obscureText: !showKey,
            decoration: InputDecoration(
              labelText: 'Claude API key',
              helperText: 'Create one at console.anthropic.com → API keys. It is stored only on this device '
                  'and is never shared with your other devices.',
              helperMaxLines: 3,
              suffixIcon: IconButton(
                icon: Icon(showKey ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => showKey = !showKey),
              ),
            ),
            onChanged: (v) {
              s.apiKey = v.trim();
              store.saveSettings();
            },
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: claudeModels.containsKey(s.model) ? s.model : claudeModels.keys.first,
            decoration: const InputDecoration(labelText: 'Model'),
            items: [
              for (final e in claudeModels.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) {
              s.model = v!;
              store.saveSettings();
            },
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: s.effort,
            decoration: const InputDecoration(
              labelText: 'Checking thoroughness',
              helperText: 'Higher is more careful with long or tricky answers but slower and costs more.',
            ),
            items: const [
              DropdownMenuItem(value: 'low', child: Text('Low – objective / MCQ papers')),
              DropdownMenuItem(value: 'medium', child: Text('Medium')),
              DropdownMenuItem(value: 'high', child: Text('High (recommended)')),
              DropdownMenuItem(value: 'xhigh', child: Text('Very high')),
              DropdownMenuItem(value: 'max', child: Text('Maximum')),
            ],
            onChanged: (v) {
              s.effort = v!;
              store.saveSettings();
            },
          ),
          const SizedBox(height: 16),
          Text('Sheets checked at the same time: ${s.concurrency}'),
          Slider(
            value: s.concurrency.toDouble(),
            min: 1,
            max: 16,
            divisions: 15,
            label: '${s.concurrency}',
            onChanged: (v) {
              s.concurrency = v.round();
              store.saveSettings();
            },
          ),
          Text(
            'More parallel checks finish a stack of 100+ sheets faster. Lower it if you see '
            '"rate limit" errors; failed sheets are retried automatically.',
            style: t.textTheme.bodySmall,
          ),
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
