// Question paper setting with AI.

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/paper_generator.dart';
import '../services/pdf_export.dart';
import '../services/store.dart';
import 'ai_engine_widgets.dart';
import 'common.dart';
import 'exams_screen.dart';
import 'shell_actions.dart';

/// List of question papers set with the app.
class PapersScreen extends StatelessWidget {
  const PapersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final papers = store.papers;
    return Scaffold(
      appBar: AppBar(title: const Text('Question papers'), actions: shellActions(context)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NewPaperScreen())),
        icon: const Icon(Icons.auto_awesome),
        label: const Text('Set a new paper'),
      ),
      body: papers.isEmpty
          ? const EmptyState(
              icon: Icons.edit_note,
              title: 'No question papers yet',
              message: 'Describe the subject, class, chapters and marks. The AI writes a balanced '
                  'paper with an answer key that you can edit, print and use for checking.')
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final p in papers)
                  ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.article_outlined)),
                    title: Text(p.title),
                    subtitle: Text('${p.subject}${p.gradeLevel.isEmpty ? '' : ' · ${p.gradeLevel}'} · '
                        '${fmtMarks(p.totalMarks)} marks · ${p.durationMinutes} min'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => PaperDetailScreen(paperId: p.id))),
                  ),
              ],
            ),
    );
  }
}

/// Form for a new question paper.
class NewPaperScreen extends StatefulWidget {
  const NewPaperScreen({super.key});
  @override
  State<NewPaperScreen> createState() => _NewPaperScreenState();
}

class _NewPaperScreenState extends State<NewPaperScreen> {
  final r = PaperRequest();
  bool generating = false;
  final _form = GlobalKey<FormState>();

  Widget _num(String label, int value, void Function(int) set) => SizedBox(
        width: 150,
        child: TextFormField(
          initialValue: '$value',
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: label),
          onChanged: (v) => set(int.tryParse(v) ?? 0),
        ),
      );

  Future<void> _generate(AppStore store) async {
    if (!_form.currentState!.validate()) return;
    setState(() => generating = true);
    try {
      final paper = await PaperGenerator(store).generate(r);
      store.upsertPaper(paper);
      if (mounted) {
        Navigator.pushReplacement(
            context, MaterialPageRoute(builder: (_) => PaperDetailScreen(paperId: paper.id)));
      }
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => generating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return Scaffold(
      appBar: AppBar(title: const Text('Set a question paper')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              decoration: const InputDecoration(labelText: 'Subject *', hintText: 'e.g. Mathematics'),
              validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
              onChanged: (v) => r.subject = v.trim(),
            ),
            TextFormField(
              decoration: const InputDecoration(labelText: 'Class / grade', hintText: 'e.g. Class 9, CBSE'),
              onChanged: (v) => r.gradeLevel = v.trim(),
            ),
            TextFormField(
              maxLines: null,
              decoration: const InputDecoration(
                  labelText: 'Chapters / topics', hintText: 'e.g. Linear equations, Polynomials, Triangles'),
              onChanged: (v) => r.topics = v.trim(),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 16, runSpacing: 8, children: [
              _num('Total marks', r.totalMarks, (v) => r.totalMarks = v),
              _num('Duration (min)', r.durationMinutes, (v) => r.durationMinutes = v),
              _num('MCQs', r.mcqCount, (v) => r.mcqCount = v),
              _num('Short answers', r.shortCount, (v) => r.shortCount = v),
              _num('Long answers', r.longCount, (v) => r.longCount = v),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: r.difficulty,
              decoration: const InputDecoration(labelText: 'Difficulty'),
              items: const [
                DropdownMenuItem(value: 'easy', child: Text('Easy')),
                DropdownMenuItem(value: 'medium', child: Text('Medium')),
                DropdownMenuItem(value: 'hard', child: Text('Hard')),
                DropdownMenuItem(value: 'mixed', child: Text('Mixed (easy → hard)')),
              ],
              onChanged: (v) => r.difficulty = v ?? 'mixed',
            ),
            TextFormField(
              initialValue: r.language,
              decoration: const InputDecoration(labelText: 'Language of the paper'),
              onChanged: (v) => r.language = v.trim(),
            ),
            TextFormField(
              maxLines: null,
              decoration: const InputDecoration(
                  labelText: 'Other instructions (optional)',
                  hintText: 'e.g. Include 2 case-based questions; internal choice in long answers'),
              onChanged: (v) => r.extraInstructions = v.trim(),
            ),
            const SizedBox(height: 16),
            Text('Syllabus or textbook pages (optional)', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (var i = 0; i < r.syllabusFiles.length; i++)
                MediaThumb(
                  store: store,
                  name: r.syllabusFiles[i],
                  onRemove: () => setState(() => r.syllabusFiles.removeAt(i)),
                ),
              OutlinedButton.icon(
                onPressed: () async {
                  final f = await pickMediaFiles(store);
                  setState(() => r.syllabusFiles.addAll(f));
                },
                icon: const Icon(Icons.attach_file),
                label: const Text('Attach'),
              ),
            ]),
            const SizedBox(height: 24),
            const Align(alignment: Alignment.centerLeft, child: AiEngineChip()),
            const SizedBox(height: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: generating ? null : () => _generate(store),
              icon: generating
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(generating ? 'Writing the paper… (this can take a minute)' : 'Generate paper'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A generated paper: edit questions, print it or use it for checking.
class PaperDetailScreen extends StatelessWidget {
  final String paperId;
  const PaperDetailScreen({super.key, required this.paperId});

  /// Dialog to change the question, its marks, options and answer.
  Future<void> _editQuestion(BuildContext context, AppStore store, QuestionPaper p, PaperQuestion q) async {
    final text = TextEditingController(text: q.text);
    final marks = TextEditingController(text: fmtMarks(q.marks));
    final options = TextEditingController(text: q.options.join('\n'));
    final answer = TextEditingController(text: q.answer);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Question ${q.number}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: text, maxLines: null, decoration: const InputDecoration(labelText: 'Question')),
              TextField(
                  controller: marks,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Marks')),
              if (q.options.isNotEmpty)
                TextField(
                    controller: options,
                    maxLines: null,
                    decoration: const InputDecoration(labelText: 'Options (one per line)')),
              TextField(controller: answer, maxLines: null, decoration: const InputDecoration(labelText: 'Answer')),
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
    q
      ..text = text.text.trim()
      ..marks = double.tryParse(marks.text) ?? q.marks
      ..answer = answer.text.trim();
    if (q.options.isNotEmpty) {
      q.options = options.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    }
    store.upsertPaper(p);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final p = store.db.papers[paperId];
    if (p == null || p.deleted) return const Scaffold(body: Center(child: Text('Paper not found')));
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(p.title),
        actions: [
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              if (await confirm(context, 'Delete paper?', 'Delete "${p.title}"?')) {
                store.deletePaper(p);
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _actions(context, store, p),
          const SizedBox(height: 16),
          Text('${p.subject}${p.gradeLevel.isEmpty ? '' : ' · ${p.gradeLevel}'} · '
              '${fmtMarks(p.totalMarks)} marks · ${p.durationMinutes} minutes',
              style: t.textTheme.titleSmall),
          if (p.generalInstructions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(p.generalInstructions, style: t.textTheme.bodySmall),
          ],
          for (final s in p.sections) ..._section(context, store, p, s),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, AppStore store, QuestionPaper p) =>
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonalIcon(
          icon: const Icon(Icons.print),
          label: const Text('Question paper PDF'),
          onPressed: () => _exportPdf(context, store, p),
        ),
        FilledButton.tonalIcon(
          icon: const Icon(Icons.key),
          label: const Text('With answer key'),
          onPressed: () => _exportPdf(context, store, p, withAnswers: true),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.fact_check),
          label: const Text('Use for checking'),
          onPressed: () => newExamDialog(context, store, template: PaperGenerator.toExam(p, '')),
        ),
      ]);

  Future<void> _exportPdf(BuildContext context, AppStore store, QuestionPaper p,
      {bool withAnswers = false}) async {
    final bytes = await PdfExporter(store).questionPaper(p, withAnswers: withAnswers);
    if (!context.mounted) return;
    await saveOrShare(
        context, bytes, '${p.title}${withAnswers ? '_answer_key' : ''}.pdf'.replaceAll(' ', '_'),
        mimeType: pdfMimeType);
  }

  List<Widget> _section(BuildContext context, AppStore store, QuestionPaper p, PaperSection s) {
    final t = Theme.of(context);
    return [
      const SizedBox(height: 16),
      Text(s.title, style: t.textTheme.titleMedium),
      if (s.instructions.isNotEmpty) Text(s.instructions, style: t.textTheme.bodySmall),
      for (final q in s.questions) _questionCard(context, store, p, q),
    ];
  }

  /// One question with its options and answer; tap to edit.
  Widget _questionCard(BuildContext context, AppStore store, QuestionPaper p, PaperQuestion q) {
    final t = Theme.of(context);
    return Card(
      child: ListTile(
        leading: Text('${q.number}.', style: t.textTheme.titleSmall),
        title: Text(q.text),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (i, option) in q.options.indexed) Text('(${optionLetter(i)}) $option'),
          const SizedBox(height: 4),
          Text('Answer: ${q.answer}', style: TextStyle(color: t.colorScheme.primary)),
        ]),
        trailing: Text('[${fmtMarks(q.marks)}]'),
        onTap: () => _editQuestion(context, store, p, q),
      ),
    );
  }
}
