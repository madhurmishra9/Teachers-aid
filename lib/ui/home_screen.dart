import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/ai_engine.dart';
import '../services/grading_service.dart';
import '../services/store.dart';
import '../services/sync/sync_manager.dart';
import 'common.dart';
import 'shell_actions.dart';

/// Start page: key numbers, shortcuts and a short explanation.
class HomeScreen extends StatelessWidget {
  final void Function(int index) onNavigate;
  const HomeScreen({super.key, required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final sync = context.watch<SyncManager>();
    final grader = context.watch<BatchGrader>();
    final t = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text("Teacher's Aid"), actions: shellActions(context)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!aiEngineReady(store.settings)) _setupCard(t, store.settings),
          if (grader.running) _progressCard(grader),
          const SizedBox(height: 8),
          _statistics(t, store, sync),
          const SizedBox(height: 16),
          Text('Quick actions', style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            _action('Take attendance', Icons.how_to_reg, 1),
            _action('Check answer sheets', Icons.document_scanner, 2),
            _action('Set a question paper', Icons.edit_note, 3),
            _action('Export marks to Excel', Icons.table_chart, 4),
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

  /// Shown until the chosen AI engine has a key or a model.
  Widget _setupCard(ThemeData t, AppSettings settings) => Card(
        color: t.colorScheme.tertiaryContainer,
        child: ListTile(
          leading: const Icon(Icons.key),
          title: Text(switch (settings.aiProvider) {
            'local' => 'Choose a local AI model to enable paper checking and paper setting',
            'openai' => 'Add your OpenAI (ChatGPT) API key to enable paper checking and paper setting',
            _ => 'Add a Claude or OpenAI (ChatGPT) API key, or choose a local AI model, to enable '
                'paper checking and paper setting',
          }),
          subtitle: const Text('Attendance, class lists, Excel reports and sync work without it.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => onNavigate(6),
        ),
      );

  Widget _progressCard(BatchGrader grader) => Card(
        child: ListTile(
          leading: const CircularProgressIndicator(),
          title: Text('Checking answer sheets: ${grader.done} of ${grader.total}'),
          subtitle: LinearProgressIndicator(value: grader.total == 0 ? null : grader.done / grader.total),
          onTap: () => onNavigate(2),
        ),
      );

  /// Key numbers, in one, two or four columns depending on the width.
  Widget _statistics(ThemeData t, AppStore store, SyncManager sync) {
    final students = store.db.students.values.where((s) => !s.deleted).length;
    final scripts = store.db.scripts.values.where((s) => !s.deleted);
    int count(ScriptStatus status) => scripts.where((s) => s.status == status).length;
    final waiting = count(ScriptStatus.pending) + count(ScriptStatus.failed);
    final today = todayIso();
    final takenToday = store.classes.where((c) => store.attendanceFor(c.id, today) != null).length;

    final tiles = [
      _tile(t, 'Classes · $students students', '${store.classes.length}', Icons.groups, 1),
      _tile(t, 'Classes with attendance today', '$takenToday / ${store.classes.length}', Icons.how_to_reg, 1),
      _tile(t, 'Sheets checked · ${count(ScriptStatus.needsReview)} need review · $waiting waiting',
          '${count(ScriptStatus.graded)}', Icons.fact_check, 2),
      _tile(t, 'Devices connected', '${sync.peers.length}', Icons.devices, 5),
    ];
    return LayoutBuilder(builder: (_, constraints) {
      final columns = switch (constraints.maxWidth) { > 900 => 4, > 520 => 2, _ => 1 };
      const gap = 8.0;
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
          // 104 is the height of a tile whose label needs two lines.
          mainAxisExtent: columns == 1 ? 104 : max(104, width / 2.6),
        ),
        children: tiles,
      );
    });
  }

  /// A number with its label; tapping it opens screen [target].
  Widget _tile(ThemeData t, String label, String value, IconData icon, int target) => Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => onNavigate(target),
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

  Widget _action(String label, IconData icon, int target) => FilledButton.tonalIcon(
        onPressed: () => onNavigate(target),
        icon: Icon(icon),
        label: Text(label),
      );
}

/// One numbered step of the explanation.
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
