import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/ai_engine.dart';
import '../services/grading_service.dart';
import '../services/store.dart';
import '../services/sync/sync_manager.dart';
import 'common.dart';
import 'shell_actions.dart';

class HomeScreen extends StatelessWidget {
  final void Function(int index) onNavigate;
  const HomeScreen({super.key, required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final sync = context.watch<SyncManager>();
    final grader = context.watch<BatchGrader>();
    final t = Theme.of(context);

    final students = store.db.students.values.where((s) => !s.deleted).length;
    final scripts = store.db.scripts.values.where((s) => !s.deleted).toList();
    final graded = scripts.where((s) => s.status == ScriptStatus.graded).length;
    final review = scripts.where((s) => s.status == ScriptStatus.needsReview).length;
    final pending = scripts
        .where((s) => s.status == ScriptStatus.pending || s.status == ScriptStatus.failed)
        .length;
    final today = todayIso();
    final takenToday = store.classes.where((c) => store.attendanceFor(c.id, today) != null).length;

    Widget stat(String label, String value, IconData icon, int nav) => Card(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => onNavigate(nav),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Icon(icon, color: t.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(value, style: t.textTheme.headlineSmall),
                    Text(label, style: t.textTheme.bodySmall),
                  ]),
                ),
              ]),
            ),
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text("Teacher's Aid"), actions: shellActions(context)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!aiEngineReady(store.settings))
            Card(
              color: t.colorScheme.tertiaryContainer,
              child: ListTile(
                leading: const Icon(Icons.key),
                title: Text(switch (store.settings.aiProvider) {
                  'local' => 'Choose a local AI model to enable paper checking and paper setting',
                  'openai' => 'Add your OpenAI (ChatGPT) API key to enable paper checking and paper setting',
                  _ => 'Add a Claude or OpenAI (ChatGPT) API key, or choose a local AI model, to enable '
                      'paper checking and paper setting',
                }),
                subtitle: const Text('Attendance, class lists, Excel reports and sync work without it.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => onNavigate(6),
              ),
            ),
          if (grader.running)
            Card(
              child: ListTile(
                leading: const CircularProgressIndicator(),
                title: Text('Checking answer sheets: ${grader.done} of ${grader.total}'),
                subtitle: LinearProgressIndicator(value: grader.total == 0 ? null : grader.done / grader.total),
                onTap: () => onNavigate(2),
              ),
            ),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, c) {
            final cols = c.maxWidth > 900 ? 4 : (c.maxWidth > 520 ? 2 : 1);
            final tiles = [
              stat('Classes · $students students', '${store.classes.length}', Icons.groups, 1),
              stat('Classes with attendance today', '$takenToday / ${store.classes.length}',
                  Icons.how_to_reg, 1),
              stat('Sheets checked · $review need review · $pending waiting', '$graded',
                  Icons.fact_check, 2),
              stat('Devices connected', '${sync.peers.length}', Icons.devices, 5),
            ];
            return GridView.count(
              crossAxisCount: cols,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: cols == 1 ? 4.2 : 2.6,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: tiles,
            );
          }),
          const SizedBox(height: 16),
          Text('Quick actions', style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
                onPressed: () => onNavigate(1),
                icon: const Icon(Icons.how_to_reg),
                label: const Text('Take attendance')),
            FilledButton.tonalIcon(
                onPressed: () => onNavigate(2),
                icon: const Icon(Icons.document_scanner),
                label: const Text('Check answer sheets')),
            FilledButton.tonalIcon(
                onPressed: () => onNavigate(3),
                icon: const Icon(Icons.edit_note),
                label: const Text('Set a question paper')),
            FilledButton.tonalIcon(
                onPressed: () => onNavigate(4),
                icon: const Icon(Icons.table_chart),
                label: const Text('Export marks to Excel')),
          ]),
          const SizedBox(height: 24),
          Text('How paper checking works', style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          const _Step(n: 1, text: 'Create an exam for a class and subject.'),
          const _Step(n: 2, text: 'Add photos or a PDF of the question paper and the answer key. '
              'The app builds a marking scheme you can review and edit.'),
          const _Step(n: 3, text: 'Photograph the answer sheets one after another (or pick hundreds of '
              'scans at once). Sheets are matched to students by the name / roll number written on them.'),
          const _Step(n: 4, text: 'Press "Check all". Every question gets marks and the reason for them. '
              'You can change any mark.'),
          const _Step(n: 5, text: 'Export an Excel sheet with every student and every subject, '
              'or marked copies of the sheets as PDF.'),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final int n;
  final String text;
  const _Step({required this.n, required this.text});
  @override
  Widget build(BuildContext context) => ListTile(
        dense: true,
        leading: CircleAvatar(radius: 13, child: Text('$n', style: const TextStyle(fontSize: 12))),
        title: Text(text),
      );
}
