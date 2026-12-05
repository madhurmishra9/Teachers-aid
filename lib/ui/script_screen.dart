// One student's answer sheet: pages, marks per question with reasons,
// manual corrections, re-checking and the marked PDF.

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/grading_service.dart';
import '../services/pdf_export.dart';
import '../services/store.dart';
import 'common.dart';

class ScriptScreen extends StatefulWidget {
  final String scriptId;
  const ScriptScreen({super.key, required this.scriptId});
  @override
  State<ScriptScreen> createState() => _ScriptScreenState();
}

class _ScriptScreenState extends State<ScriptScreen> {
  bool grading = false;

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

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final s = store.db.scripts[widget.scriptId];
    final exam = store.examById(s?.examId);
    if (s == null || s.deleted || exam == null) {
      return const Scaffold(body: Center(child: Text('Sheet not found')));
    }
    final students = store.studentsOf(exam.classId);
    final t = Theme.of(context);
    final graded = s.grades.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(store.studentById(s.studentId)?.name ?? 'Answer sheet'),
        actions: [
          if (graded)
            IconButton(
              tooltip: 'Marked copy (PDF)',
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: () async {
                final bytes = await PdfExporter(store).markedScript(exam, s);
                if (!context.mounted) return;
                final who = store.studentById(s.studentId)?.name ?? 'student';
                await saveOrShare(context, bytes, '${exam.subject}_${who}_marked.pdf'.replaceAll(' ', '_'),
                    mimeType: 'application/pdf');
              },
            ),
          IconButton(
            tooltip: 'Delete sheet',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              if (await confirm(context, 'Delete this answer sheet?', 'Its photos and marks will be removed.')) {
                store.deleteScript(s);
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SizedBox(
            height: 120,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (var i = 0; i < s.pageFiles.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: MediaThumb(
                    store: store,
                    name: s.pageFiles[i],
                    size: 110,
                    onTap: () => Navigator.push(context,
                        MaterialPageRoute(builder: (_) => ImageViewer(store: store, files: s.pageFiles, initial: i))),
                  ),
                ),
              Center(
                child: IconButton.outlined(
                  tooltip: 'Add a page',
                  onPressed: () async {
                    final more = cameraAvailable
                        ? [?await capturePhoto(store)]
                        : await pickMediaFiles(store);
                    s.pageFiles.addAll(more);
                    if (more.isNotEmpty) {
                      s.status = ScriptStatus.pending;
                      store.upsertScript(s);
                    }
                  },
                  icon: const Icon(Icons.add),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: students.any((x) => x.id == s.studentId) ? s.studentId : null,
            decoration: InputDecoration(
              labelText: 'Student',
              helperText: s.detectedName.isEmpty && s.detectedRoll.isEmpty
                  ? null
                  : 'Written on sheet: ${s.detectedName}${s.detectedRoll.isEmpty ? '' : ' (roll ${s.detectedRoll})'}',
            ),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('— not assigned —')),
              for (final st in students)
                DropdownMenuItem<String?>(
                    value: st.id, child: Text('${st.rollNo.isEmpty ? '' : '${st.rollNo}. '}${st.name}')),
            ],
            onChanged: (v) {
              s.studentId = v;
              if (s.status == ScriptStatus.needsReview && s.error.contains('match')) {
                s
                  ..status = ScriptStatus.graded
                  ..error = '';
              }
              store.upsertScript(s);
            },
          ),
          const SizedBox(height: 12),
          if (s.error.isNotEmpty)
            Card(
              color: s.status == ScriptStatus.failed ? t.colorScheme.errorContainer : t.colorScheme.tertiaryContainer,
              child: Padding(padding: const EdgeInsets.all(12), child: Text(s.error)),
            ),
          Row(children: [
            Expanded(
              child: Text(
                graded ? 'Total: ${fmtMarks(s.total)} / ${fmtMarks(exam.maxMarks)}' : 'Not checked yet',
                style: t.textTheme.headlineSmall,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: grading ? null : () => _regrade(store, exam, s),
              icon: grading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(graded ? 'Check again' : 'Check now'),
            ),
          ]),
          if (s.status == ScriptStatus.needsReview)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  s
                    ..status = ScriptStatus.graded
                    ..error = '';
                  store.upsertScript(s);
                },
                icon: const Icon(Icons.done_all),
                label: const Text('Mark as reviewed'),
              ),
            ),
          if (s.teacherEdited) Text('Edited by teacher', style: t.textTheme.bodySmall),
          const SizedBox(height: 8),
          for (final g in s.grades)
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: g.awarded >= g.maxMarks
                      ? Colors.green.shade100
                      : g.awarded == 0
                          ? t.colorScheme.errorContainer
                          : Colors.orange.shade100,
                  child: Text('Q${g.number}', style: const TextStyle(fontSize: 11, color: Colors.black87)),
                ),
                title: Text('${fmtMarks(g.awarded)} / ${fmtMarks(g.maxMarks)}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(g.reason),
                  if (g.studentAnswerSummary.isNotEmpty)
                    Text('Student wrote: ${g.studentAnswerSummary}',
                        style: t.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
                ]),
                isThreeLine: true,
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => _editGrade(store, s, g),
              ),
            ),
          if (s.overallFeedback.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Overall feedback', style: t.textTheme.titleSmall),
            Text(s.overallFeedback),
          ],
        ],
      ),
    );
  }
}
