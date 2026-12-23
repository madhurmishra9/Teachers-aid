// One student's answer sheet: pages, marks per question with reasons,
// manual corrections, re-checking and the marked PDF.

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/grading_service.dart';
import '../services/pdf_export.dart';
import '../services/store.dart';
import 'common.dart';

/// One student's answer sheet with its marks.
class ScriptScreen extends StatefulWidget {
  final String scriptId;
  const ScriptScreen({super.key, required this.scriptId});
  @override
  State<ScriptScreen> createState() => _ScriptScreenState();
}

class _ScriptScreenState extends State<ScriptScreen> {
  bool grading = false;

  /// Checks this one sheet (again) with the AI.
  Future<void> _regrade(AppStore store, Exam exam, AnswerScript s) async {
    setState(() => grading = true);
    s.status = ScriptStatus.grading;
    store.upsertScript(s);
    try {
      await GradingService(store).gradeScript(exam, s);
    } catch (e) {
      s
        ..status = ScriptStatus.failed
        ..error = '$e';
      if (mounted) showSnack(context, '$e');
    }
    store.upsertScript(s);
    if (mounted) setState(() => grading = false);
  }

  /// Dialog to correct the marks or the reason for one question.
  Future<void> _editGrade(AppStore store, AnswerScript s, QuestionGrade g) async {
    final marks = TextEditingController(text: fmtMarks(g.awarded));
    final reason = TextEditingController(text: g.reason);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Q${g.number} (max ${fmtMarks(g.maxMarks)})'),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: marks,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Marks awarded'),
            ),
            TextField(
                controller: reason, maxLines: null, decoration: const InputDecoration(labelText: 'Reason')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final v = double.tryParse(marks.text.trim());
    if (v != null) g.awarded = v.clamp(0, g.maxMarks).toDouble();
    g.reason = reason.text.trim();
    s.teacherEdited = true;
    store.upsertScript(s);
  }

  Future<void> _exportPdf(AppStore store, Exam exam, AnswerScript s) async {
    final bytes = await PdfExporter(store).markedScript(exam, s);
    if (!mounted) return;
    final who = store.studentById(s.studentId)?.name ?? 'student';
    await saveOrShare(context, bytes, '${exam.subject}_${who}_marked.pdf'.replaceAll(' ', '_'),
        mimeType: pdfMimeType);
  }

  Future<void> _delete(AppStore store, AnswerScript s) async {
    if (!await confirm(context, 'Delete this answer sheet?', 'Its photos and marks will be removed.')) return;
    store.deleteScript(s);
    if (mounted) Navigator.pop(context);
  }

  /// Adds a forgotten page. The sheet then has to be checked again.
  Future<void> _addPages(AppStore store, AnswerScript s) async {
    final more = cameraAvailable ? [?await capturePhoto(store)] : await pickMediaFiles(store);
    if (more.isEmpty) return;
    s
      ..pageFiles.addAll(more)
      ..status = ScriptStatus.pending;
    store.upsertScript(s);
  }

  void _assignStudent(AppStore store, AnswerScript s, String? studentId) {
    s.studentId = studentId;
    // Choosing the student settles a "could not match" note.
    if (s.status == ScriptStatus.needsReview && s.error.contains('match')) {
      _clearReview(s);
    }
    store.upsertScript(s);
  }

  void _clearReview(AnswerScript s) => s
    ..status = ScriptStatus.graded
    ..error = '';

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final s = store.db.scripts[widget.scriptId];
    final exam = store.examById(s?.examId);
    if (s == null || s.deleted || exam == null) {
      return const Scaffold(body: Center(child: Text('Sheet not found')));
    }
    final t = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(store.studentById(s.studentId)?.name ?? 'Answer sheet'),
        actions: [
          if (s.grades.isNotEmpty)
            IconButton(
              tooltip: 'Marked copy (PDF)',
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: () => _exportPdf(store, exam, s),
            ),
          IconButton(
            tooltip: 'Delete sheet',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(store, s),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _pages(store, s),
          const SizedBox(height: 12),
          _studentPicker(store, s, store.studentsOf(exam.classId)),
          const SizedBox(height: 12),
          if (s.error.isNotEmpty) _messageCard(s),
          _totalRow(store, exam, s),
          if (s.status == ScriptStatus.needsReview) _reviewedButton(store, s),
          if (s.teacherEdited) Text('Edited by teacher', style: t.textTheme.bodySmall),
          const SizedBox(height: 8),
          for (final g in s.grades) _gradeCard(store, s, g),
          if (s.overallFeedback.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Overall feedback', style: t.textTheme.titleSmall),
            Text(s.overallFeedback),
          ],
        ],
      ),
    );
  }

  /// Thumbnails of the photographed pages, and a button to add one.
  Widget _pages(AppStore store, AnswerScript s) => SizedBox(
        height: 120,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final (i, file) in s.pageFiles.indexed)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: MediaThumb(
                store: store,
                name: file,
                size: 110,
                onTap: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => ImageViewer(store: store, files: s.pageFiles, initial: i))),
              ),
            ),
          Center(
            child: IconButton.outlined(
              tooltip: 'Add a page',
              onPressed: () => _addPages(store, s),
              icon: const Icon(Icons.add),
            ),
          ),
        ]),
      );

  Widget _studentPicker(AppStore store, AnswerScript s, List<Student> students) =>
      DropdownButtonFormField<String?>(
        // The student may have been removed from the class since.
        initialValue: students.any((x) => x.id == s.studentId) ? s.studentId : null,
        decoration: InputDecoration(labelText: 'Student', helperText: _writtenOnSheet(s)),
        items: [
          const DropdownMenuItem<String?>(value: null, child: Text('— not assigned —')),
          for (final st in students)
            DropdownMenuItem<String?>(
                value: st.id, child: Text(st.rollNo.isEmpty ? st.name : '${st.rollNo}. ${st.name}')),
        ],
        onChanged: (id) => _assignStudent(store, s, id),
      );

  /// The name and roll number the AI read, or null if it found neither.
  String? _writtenOnSheet(AnswerScript s) {
    if (s.detectedName.isEmpty && s.detectedRoll.isEmpty) return null;
    final roll = s.detectedRoll.isEmpty ? '' : ' (roll ${s.detectedRoll})';
    return 'Written on sheet: ${s.detectedName}$roll';
  }

  /// Why the check failed, or what the teacher should look at.
  Widget _messageCard(AnswerScript s) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: s.status == ScriptStatus.failed ? colors.errorContainer : colors.tertiaryContainer,
      child: Padding(padding: const EdgeInsets.all(12), child: Text(s.error)),
    );
  }

  Widget _totalRow(AppStore store, Exam exam, AnswerScript s) {
    final graded = s.grades.isNotEmpty;
    return Row(children: [
      Expanded(
        child: Text(
          graded ? 'Total: ${fmtMarks(s.total)} / ${fmtMarks(exam.maxMarks)}' : 'Not checked yet',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
      ),
      FilledButton.tonalIcon(
        onPressed: grading ? null : () => _regrade(store, exam, s),
        icon: grading ? buttonSpinner : const Icon(Icons.auto_awesome),
        label: Text(graded ? 'Check again' : 'Check now'),
      ),
    ]);
  }

  Widget _reviewedButton(AppStore store, AnswerScript s) => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () {
            _clearReview(s);
            store.upsertScript(s);
          },
          icon: const Icon(Icons.done_all),
          label: const Text('Mark as reviewed'),
        ),
      );

  /// Marks and reason for one question; tap to correct them.
  Widget _gradeCard(AppStore store, AnswerScript s, QuestionGrade g) => Card(
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: _gradeColor(g),
            child: Text('Q${g.number}', style: const TextStyle(fontSize: 11, color: Colors.black87)),
          ),
          title: Text('${fmtMarks(g.awarded)} / ${fmtMarks(g.maxMarks)}',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(g.reason),
            if (g.studentAnswerSummary.isNotEmpty)
              Text('Student wrote: ${g.studentAnswerSummary}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
          ]),
          isThreeLine: true,
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _editGrade(store, s, g),
        ),
      );

  /// Green for full marks, red for none, orange for part marks.
  Color _gradeColor(QuestionGrade g) {
    if (g.awarded >= g.maxMarks) return Colors.green.shade100;
    return g.awarded == 0 ? Theme.of(context).colorScheme.errorContainer : Colors.orange.shade100;
  }
}
