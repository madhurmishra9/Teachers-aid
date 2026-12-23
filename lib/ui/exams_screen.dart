// Paper checking: the list of exams and, for each exam, its marking scheme,
// answer sheets and results.

import 'dart:math';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/ai_engine.dart';
import '../services/excel_export.dart';
import '../services/grading_service.dart';
import '../services/pdf_export.dart';
import '../services/store.dart';
import 'ai_engine_widgets.dart';
import 'common.dart';
import 'scan_screen.dart';
import 'script_screen.dart';
import 'shell_actions.dart';

/// All exams, optionally limited to one class.
class ExamsScreen extends StatefulWidget {
  const ExamsScreen({super.key});
  @override
  State<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends State<ExamsScreen> {
  String? classFilter;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final exams = store.examsOf(classFilter);
    return Scaffold(
      appBar: AppBar(title: const Text('Paper checking'), actions: shellActions(context)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => newExamDialog(context, store),
        icon: const Icon(Icons.add),
        label: const Text('New exam'),
      ),
      body: Column(children: [
        if (store.classes.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              ChoiceChip(
                  label: const Text('All classes'),
                  selected: classFilter == null,
                  onSelected: (_) => setState(() => classFilter = null)),
              for (final c in store.classes)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: ChoiceChip(
                      label: Text('${c.name} ${c.section}'.trim()),
                      selected: classFilter == c.id,
                      onSelected: (_) => setState(() => classFilter = c.id)),
                ),
            ]),
          ),
        Expanded(
          child: exams.isEmpty
              ? const EmptyState(
                  icon: Icons.fact_check_outlined,
                  title: 'No exams yet',
                  message: 'Create an exam for a class and subject, add the question paper and '
                      'answer key, then add the students\' answer sheets.')
              : ListView(
                  padding: const EdgeInsets.only(bottom: 88),
                  children: [
                    for (final e in exams) _examTile(store, e),
                  ],
                ),
        ),
      ]),
    );
  }

  Widget _examTile(AppStore store, Exam e) {
    final scripts = store.scriptsOf(e.id);
    final checked = scripts.where((s) => s.isChecked).length;
    final cls = store.classById(e.classId);
    return ListTile(
      leading: const CircleAvatar(child: Icon(Icons.description_outlined)),
      title: Text('${e.subject} – ${e.title}'),
      subtitle: Text('${cls?.name ?? 'No class'} ${cls?.section ?? ''} · ${e.date} · '
          '${e.rubric.isEmpty ? 'no marking scheme' : '${fmtMarks(e.maxMarks)} marks'} · '
          '$checked/${scripts.length} sheets checked'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => ExamDetailScreen(examId: e.id))),
    );
  }
}

/// Asks for class, subject and name, then creates the exam and opens it.
/// [template] is an exam prepared from a generated question paper.
Future<Exam?> newExamDialog(BuildContext context, AppStore store, {Exam? template}) async {
  if (store.classes.isEmpty) {
    showSnack(context, 'Create a class with its students first (Classes tab).');
    return null;
  }
  String classId = store.classes.first.id;
  final subject = TextEditingController(text: template?.subject);
  final title = TextEditingController(text: template?.title ?? 'Unit test');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('New exam'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            initialValue: classId,
            decoration: const InputDecoration(labelText: 'Class'),
            items: [
              for (final c in store.classes)
                DropdownMenuItem(value: c.id, child: Text('${c.name} ${c.section}'.trim())),
            ],
            onChanged: (v) => setS(() => classId = v!),
          ),
          TextField(
              controller: subject,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Subject', hintText: 'e.g. Science')),
          TextField(controller: title, decoration: const InputDecoration(labelText: 'Exam name')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    ),
  );
  if (ok != true || subject.text.trim().isEmpty) return null;
  final exam = template ?? Exam(classId: classId, subject: '', title: '');
  exam
    ..classId = classId
    ..subject = subject.text.trim()
    ..title = title.text.trim().isEmpty ? 'Exam' : title.text.trim();
  store.upsertExam(exam);
  if (context.mounted) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ExamDetailScreen(examId: exam.id)));
  }
  return exam;
}

/// One exam with its three steps: paper and key, answer sheets, results.
class ExamDetailScreen extends StatelessWidget {
  final String examId;
  const ExamDetailScreen({super.key, required this.examId});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final exam = store.examById(examId);
    if (exam == null) return const Scaffold(body: Center(child: Text('Exam not found')));
    return DefaultTabController(
      length: 3,
      initialIndex: exam.rubric.isEmpty ? 0 : 1,
      child: Scaffold(
        appBar: AppBar(
          title: Text('${exam.subject} – ${exam.title}'),
          actions: [
            IconButton(
              tooltip: 'Delete exam',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                if (await confirm(context, 'Delete exam?',
                    'The exam, its marking scheme and all checked sheets will be removed.')) {
                  store.deleteExam(exam);
                  if (context.mounted) Navigator.pop(context);
                }
              },
            ),
          ],
          bottom: const TabBar(tabs: [
            Tab(text: 'Paper & key', icon: Icon(Icons.rule)),
            Tab(text: 'Answer sheets', icon: Icon(Icons.document_scanner)),
            Tab(text: 'Results', icon: Icon(Icons.leaderboard)),
          ]),
        ),
        body: TabBarView(children: [
          _SetupTab(exam: exam),
          _SheetsTab(exam: exam),
          _ResultsTab(exam: exam),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tab 1 – question paper, answer key, marking scheme
// ---------------------------------------------------------------------------

class _SetupTab extends StatefulWidget {
  final Exam exam;
  const _SetupTab({required this.exam});
  @override
  State<_SetupTab> createState() => _SetupTabState();
}

class _SetupTabState extends State<_SetupTab> {
  bool building = false;
  late final keyText = TextEditingController(text: widget.exam.answerKeyText);
  late final instructions = TextEditingController(text: widget.exam.gradingInstructions);

  /// Adds photos or PDFs to [target], a file list of this exam.
  Future<void> _addFiles(AppStore store, List<String> target, {bool camera = false}) async {
    if (camera) {
      final n = await capturePhoto(store);
      if (n != null) target.add(n);
    } else {
      target.addAll(await pickMediaFiles(store));
    }
    store.upsertExam(widget.exam);
  }

  /// Lets the AI write the marking scheme from the paper and answer key.
  Future<void> _build(AppStore store) async {
    widget.exam
      ..answerKeyText = keyText.text
      ..gradingInstructions = instructions.text;
    if (widget.exam.rubric.isNotEmpty &&
        !await confirm(context, 'Rebuild marking scheme?',
            'The current marking scheme (including your edits) will be replaced.',
            ok: 'Rebuild')) {
      return;
    }
    setState(() => building = true);
    try {
      final rubric = await GradingService(store).buildRubric(widget.exam);
      widget.exam.rubric = rubric;
      store.upsertExam(widget.exam);
      if (mounted) {
        showSnack(context, 'Marking scheme ready: ${rubric.length} questions, '
            '${fmtMarks(widget.exam.maxMarks)} marks. Please review it.');
      }
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => building = false);
    }
  }

  /// Dialog for a new question of the marking scheme, or for changing [q].
  Future<void> _editQuestion(AppStore store, [RubricQuestion? q]) async {
    final number = TextEditingController(text: q?.number ?? '${widget.exam.rubric.length + 1}');
    final marks = TextEditingController(text: q == null ? '' : fmtMarks(q.maxMarks));
    final question = TextEditingController(text: q?.question);
    final answer = TextEditingController(text: q?.modelAnswer);
    final criteria = TextEditingController(text: q?.markingCriteria);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(q == null ? 'Add question' : 'Edit question ${q.number}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Expanded(child: TextField(controller: number, decoration: const InputDecoration(labelText: 'Number'))),
                const SizedBox(width: 12),
                Expanded(
                    child: TextField(
                        controller: marks,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Max marks'))),
              ]),
              TextField(controller: question, maxLines: null, decoration: const InputDecoration(labelText: 'Question')),
              TextField(controller: answer, maxLines: null, decoration: const InputDecoration(labelText: 'Model answer')),
              TextField(
                  controller: criteria,
                  maxLines: null,
                  decoration: const InputDecoration(labelText: 'How marks are given (part marks)')),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final rq = q ?? RubricQuestion(number: '', maxMarks: 0);
    rq
      ..number = number.text.trim()
      ..maxMarks = double.tryParse(marks.text.trim()) ?? rq.maxMarks
      ..question = question.text.trim()
      ..modelAnswer = answer.text.trim()
      ..markingCriteria = criteria.text.trim();
    if (q == null) widget.exam.rubric.add(rq);
    store.upsertExam(widget.exam);
  }

  /// Card with the photos / PDFs of the question paper or the answer key.
  Widget _files(AppStore store, String title, List<String> files) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < files.length; i++)
              MediaThumb(
                store: store,
                name: files[i],
                onTap: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => ImageViewer(store: store, files: files, initial: i))),
                onRemove: () {
                  files.removeAt(i);
                  store.upsertExam(widget.exam);
                },
              ),
            OutlinedButton.icon(
                onPressed: () => _addFiles(store, files),
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: const Text('Add photos / PDF')),
            if (cameraAvailable)
              OutlinedButton.icon(
                  onPressed: () => _addFiles(store, files, camera: true),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('Camera')),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final exam = widget.exam;
    final t = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _files(store, '1. Question paper', exam.questionPaperFiles),
        _files(store, '2. Answer key / marking scheme (optional – the AI can write one)', exam.answerKeyFiles),
        _notesCard(store),
        const SizedBox(height: 8),
        const Align(alignment: Alignment.centerLeft, child: AiEngineChip()),
        const SizedBox(height: 4),
        _buildButton(store),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: Text(
                'Marking scheme · ${exam.rubric.length} questions · ${fmtMarks(exam.maxMarks)} marks',
                style: t.textTheme.titleMedium),
          ),
          TextButton.icon(
              onPressed: () => _editQuestion(store), icon: const Icon(Icons.add), label: const Text('Add')),
        ]),
        if (exam.rubric.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No questions yet. Build the scheme with AI, or add questions by hand.'),
          ),
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (a, b) {
            exam.rubric.insert(b, exam.rubric.removeAt(a));
            store.upsertExam(exam);
          },
          children: [
            for (final (i, q) in exam.rubric.indexed) _questionCard(store, i, q),
          ],
        ),
      ],
    );
  }

  /// Typed answer key and special checking instructions.
  Widget _notesCard(AppStore store) {
    final exam = widget.exam;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          TextField(
            controller: keyText,
            maxLines: null,
            decoration: const InputDecoration(
                labelText: 'Typed answer key or notes (optional)',
                hintText: 'e.g. Q1 (b), Q2 (d)… or key points for long answers'),
            onChanged: (v) {
              exam.answerKeyText = v;
              store.upsertExam(exam);
            },
          ),
          TextField(
            controller: instructions,
            maxLines: null,
            decoration: const InputDecoration(
                labelText: 'Instructions for checking (optional)',
                hintText: 'e.g. Deduct ½ mark for missing units. Ignore spelling mistakes.'),
            onChanged: (v) {
              exam.gradingInstructions = v;
              store.upsertExam(exam);
            },
          ),
        ]),
      ),
    );
  }

  Widget _buildButton(AppStore store) {
    if (building) {
      return FilledButton.icon(
          onPressed: null, icon: buttonSpinner, label: const Text('Reading the paper…'));
    }
    return FilledButton.icon(
      onPressed: () => _build(store),
      icon: const Icon(Icons.auto_awesome),
      label: Text(widget.exam.rubric.isEmpty
          ? '3. Build marking scheme with AI'
          : 'Rebuild marking scheme with AI'),
    );
  }

  /// One question of the marking scheme: tap to edit, drag to reorder.
  Widget _questionCard(AppStore store, int index, RubricQuestion q) => Card(
        key: ValueKey('q$index-${q.number}'),
        child: ListTile(
          leading: ReorderableDragStartListener(index: index, child: const Icon(Icons.drag_indicator)),
          title: Text('Q${q.number}  ·  ${fmtMarks(q.maxMarks)} marks'),
          subtitle: Text(
            [q.question, if (q.modelAnswer.isNotEmpty) 'Answer: ${q.modelAnswer}'].join('\n'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _editQuestion(store, q),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              widget.exam.rubric.removeAt(index);
              store.upsertExam(widget.exam);
            },
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// Tab 2 – answer sheets and batch checking
// ---------------------------------------------------------------------------

class _SheetsTab extends StatefulWidget {
  final Exam exam;
  const _SheetsTab({required this.exam});
  @override
  State<_SheetsTab> createState() => _SheetsTabState();
}

class _SheetsTabState extends State<_SheetsTab> {
  ScriptStatus? filter;

  IconData _icon(ScriptStatus s) => switch (s) {
        ScriptStatus.pending => Icons.hourglass_empty,
        ScriptStatus.grading => Icons.autorenew,
        ScriptStatus.graded => Icons.check_circle,
        ScriptStatus.needsReview => Icons.flag,
        ScriptStatus.failed => Icons.error,
      };

  Color _color(BuildContext c, ScriptStatus s) => switch (s) {
        ScriptStatus.graded => Colors.green.shade600,
        ScriptStatus.needsReview => Colors.orange.shade700,
        ScriptStatus.failed => Theme.of(c).colorScheme.error,
        _ => Theme.of(c).colorScheme.outline,
      };

  String _label(ScriptStatus s) => switch (s) {
        ScriptStatus.pending => 'Waiting',
        ScriptStatus.grading => 'Checking',
        ScriptStatus.graded => 'Checked',
        ScriptStatus.needsReview => 'Needs review',
        ScriptStatus.failed => 'Failed',
      };

  void _checkAll(BatchGrader grader) {
    if (widget.exam.rubric.isEmpty) {
      showSnack(context, 'Build the marking scheme first (Paper & key tab).');
      return;
    }
    grader.run(widget.exam);
  }

  Future<void> _recheckAll(BatchGrader grader, int sheetCount) async {
    final sure = await confirm(context, 'Check every sheet again?',
        'All $sheetCount sheets will be re-checked, replacing current marks (including your edits).',
        ok: 'Re-check');
    if (sure) grader.run(widget.exam, regradeAll: true);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final grader = context.watch<BatchGrader>();
    final all = store.scriptsOf(widget.exam.id);
    final shown = filter == null ? all : all.where((s) => s.status == filter).toList();
    // The grader handles one exam at a time, which may be a different one.
    final runningHere = grader.running && grader.examId == widget.exam.id;

    return Column(children: [
      _actions(grader, all, runningHere: runningHere),
      if (runningHere) _progress(store, grader),
      if (all.isNotEmpty) _filterChips(all),
      Expanded(
        child: all.isEmpty
            ? const EmptyState(
                icon: Icons.document_scanner_outlined,
                title: 'No answer sheets yet',
                message: 'Photograph each student\'s sheet one after another, or import many '
                    'scans at once. Photos taken on a phone appear here on your computer after sync.')
            : ListView.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) => _sheetTile(store, shown[i], all.indexOf(shown[i]) + 1),
              ),
      ),
    ]);
  }

  /// Buttons to add sheets and to start, stop or repeat the checking.
  Widget _actions(BatchGrader grader, List<AnswerScript> all, {required bool runningHere}) {
    final waiting =
        all.where((s) => s.status == ScriptStatus.pending || s.status == ScriptStatus.failed).length;
    final canStart = waiting > 0 && !grader.running;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        const AiEngineChip(),
        FilledButton.tonalIcon(
          onPressed: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => ScanScreen(examId: widget.exam.id))),
          icon: const Icon(Icons.add_a_photo),
          label: const Text('Add answer sheets'),
        ),
        if (runningHere)
          OutlinedButton.icon(
              onPressed: grader.cancel, icon: const Icon(Icons.stop), label: const Text('Stop'))
        else
          FilledButton.icon(
            onPressed: canStart ? () => _checkAll(grader) : null,
            icon: const Icon(Icons.auto_awesome),
            label: Text('Check all ($waiting)'),
          ),
        if (!grader.running && all.isNotEmpty)
          TextButton(
            onPressed: () => _recheckAll(grader, all.length),
            child: const Text('Re-check all'),
          ),
      ]),
    );
  }

  Widget _progress(AppStore store, BatchGrader grader) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(children: [
          LinearProgressIndicator(value: grader.total == 0 ? null : grader.done / grader.total),
          const SizedBox(height: 4),
          Text('Checked ${grader.done} of ${grader.total}'
              '${grader.failed > 0 ? ' · ${grader.failed} failed' : ''}'
              ' · ${aiConcurrency(store.settings)} at a time'),
        ]),
      );

  /// "All" plus one chip for every status that occurs.
  Widget _filterChips(List<AnswerScript> all) {
    int count(ScriptStatus status) => all.where((s) => s.status == status).length;
    const filters = [
      ScriptStatus.pending,
      ScriptStatus.graded,
      ScriptStatus.needsReview,
      ScriptStatus.failed,
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        ChoiceChip(
            label: Text('All ${all.length}'),
            selected: filter == null,
            onSelected: (_) => setState(() => filter = null)),
        for (final status in filters.where((s) => count(s) > 0))
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: ChoiceChip(
              avatar: Icon(_icon(status), size: 16, color: _color(context, status)),
              label: Text('${_label(status)} ${count(status)}'),
              selected: filter == status,
              onSelected: (_) => setState(() => filter = status),
            ),
          ),
      ]),
    );
  }

  /// [number] is the sheet's position, used while the student is unknown.
  Widget _sheetTile(AppStore store, AnswerScript s, int number) => ListTile(
        leading: s.pageFiles.isEmpty
            ? const Icon(Icons.image_not_supported)
            : MediaThumb(store: store, name: s.pageFiles.first, size: 44),
        title: Text(_studentName(store, s) ?? 'Sheet $number'),
        subtitle: Text(
          ['${s.pageFiles.length} page(s)', if (s.error.isNotEmpty) s.error].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (s.isChecked)
            Text('${fmtMarks(s.total)}/${fmtMarks(widget.exam.maxMarks)}',
                style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(width: 8),
          _statusIcon(s.status),
        ]),
        onTap: () => Navigator.push(
            context, MaterialPageRoute(builder: (_) => ScriptScreen(scriptId: s.id))),
      );

  /// The assigned student, or the name read from the sheet, if any.
  String? _studentName(AppStore store, AnswerScript s) {
    final student = store.studentById(s.studentId);
    if (student != null) return student.name;
    return s.detectedName.isEmpty ? null : '${s.detectedName} (not matched)';
  }

  Widget _statusIcon(ScriptStatus status) => status == ScriptStatus.grading
      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
      : Icon(_icon(status), color: _color(context, status));
}

// ---------------------------------------------------------------------------
// Tab 3 – results
// ---------------------------------------------------------------------------

class _ResultsTab extends StatelessWidget {
  final Exam exam;
  const _ResultsTab({required this.exam});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final students = store.studentsOf(exam.classId);
    final byStudent = {
      for (final s in store.scriptsOf(exam.id))
        if (s.isChecked && s.studentId != null) s.studentId!: s,
    };

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(
            icon: const Icon(Icons.table_chart),
            label: const Text('Excel for this exam'),
            onPressed: () => _exportExcel(context, store),
          ),
          FilledButton.tonalIcon(
            icon: const Icon(Icons.picture_as_pdf),
            label: const Text('Marked copies (PDF)'),
            onPressed: byStudent.isEmpty
                ? null
                : () => _exportMarkedCopies(context, store, [for (final s in students) ?byStudent[s.id]]),
          ),
        ]),
        const SizedBox(height: 12),
        if (byStudent.isNotEmpty)
          Text(_statistics([for (final s in byStudent.values) s.total], students.length)),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            showCheckboxColumn: false,
            columns: [
              const DataColumn(label: Text('Roll')),
              const DataColumn(label: Text('Name')),
              for (final q in exam.rubric) DataColumn(numeric: true, label: Text('Q${q.number}')),
              DataColumn(numeric: true, label: Text('Total /${fmtMarks(exam.maxMarks)}')),
            ],
            rows: [for (final s in students) _resultRow(context, s, byStudent[s.id])],
          ),
        ),
      ],
    );
  }

  /// Average, highest and lowest total. [totals] must not be empty.
  String _statistics(List<double> totals, int studentCount) {
    final average = totals.reduce((a, b) => a + b) / totals.length;
    final highest = totals.reduce(max);
    final lowest = totals.reduce(min);
    return 'Checked ${totals.length} of $studentCount · average ${fmtMarks(average)} · '
        'highest ${fmtMarks(highest)} · lowest ${fmtMarks(lowest)} (out of ${fmtMarks(exam.maxMarks)})';
  }

  /// Marks of one student; "AB" (absent) if there is no checked sheet.
  DataRow _resultRow(BuildContext context, Student student, AnswerScript? script) {
    String marksFor(RubricQuestion q) {
      final grade = script?.grades.where((g) => g.number == q.number).firstOrNull;
      return grade == null ? '' : fmtMarks(grade.awarded);
    }

    return DataRow(
      onSelectChanged: script == null
          ? null
          : (_) => Navigator.push(
              context, MaterialPageRoute(builder: (_) => ScriptScreen(scriptId: script.id))),
      cells: [
        DataCell(Text(student.rollNo)),
        DataCell(Text(student.name)),
        for (final q in exam.rubric) DataCell(Text(marksFor(q))),
        DataCell(Text(script == null ? 'AB' : fmtMarks(script.total))),
      ],
    );
  }

  Future<void> _exportExcel(BuildContext context, AppStore store) async {
    final bytes =
        ExcelExporter(store).build(classId: exam.classId, exams: [exam], includeAttendance: false);
    await saveOrShare(context, Uint8List.fromList(bytes),
        '${exam.subject}_${exam.title}_marks.xlsx'.replaceAll(' ', '_'),
        mimeType: excelMimeType);
  }

  Future<void> _exportMarkedCopies(
      BuildContext context, AppStore store, List<AnswerScript> scripts) async {
    showSnack(context, 'Preparing ${scripts.length} marked sheets…');
    final bytes = await PdfExporter(store).markedScripts(exam, scripts);
    if (!context.mounted) return;
    await saveOrShare(context, bytes, '${exam.subject}_${exam.title}_marked.pdf'.replaceAll(' ', '_'),
        mimeType: pdfMimeType);
  }
}
