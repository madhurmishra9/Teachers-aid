// Excel export: choose a class, the exams and the layout.

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/excel_export.dart';
import '../services/store.dart';
import 'common.dart';
import 'shell_actions.dart';

/// Exports marks and attendance of a class to Excel.
class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});
  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  String? classId;
  final Set<String> examIds = {};
  bool subjectsAsRows = false;
  bool questionSheets = true;
  bool attendance = true;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final classes = store.classes;
    if (classes.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Excel reports'), actions: shellActions(context)),
        body: const EmptyState(
            icon: Icons.table_chart_outlined,
            title: 'Nothing to export yet',
            message: 'Create a class, take attendance or check some papers first.'),
      );
    }
    // Start with the first class, also when the chosen one was deleted.
    if (store.classById(classId) == null) classId = classes.first.id;
    final exams = store.examsOf(classId);
    // Forget exams that were deleted, here or on a synced device.
    examIds.removeWhere((id) => !exams.any((e) => e.id == id));
    final selected = exams.where((e) => examIds.contains(e.id)).toList()
      ..sort((a, b) => a.subject.toLowerCase().compareTo(b.subject.toLowerCase()));

    return Scaffold(
      appBar: AppBar(title: const Text('Excel reports'), actions: shellActions(context)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: classId,
            decoration: const InputDecoration(labelText: 'Class'),
            items: [
              for (final c in classes) DropdownMenuItem(value: c.id, child: Text('${c.name} ${c.section}'.trim())),
            ],
            onChanged: (v) => setState(() {
              classId = v;
              examIds.clear();
            }),
          ),
          const SizedBox(height: 16),
          ..._examPicker(store, exams),
          const Divider(),
          ..._layoutOptions(),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: selected.isEmpty && !attendance ? null : () => _export(store, selected),
            icon: const Icon(Icons.download),
            label: const Text('Export Excel (.xlsx)'),
          ),
          const SizedBox(height: 8),
          Text(
            'Students without a checked sheet for a subject are shown as "AB". '
            'The file opens in Excel, Google Sheets, LibreOffice and Numbers.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// Heading with an "All / None" button and a checkbox for every exam.
  List<Widget> _examPicker(AppStore store, List<Exam> exams) {
    final allSelected = exams.isNotEmpty && examIds.length == exams.length;
    return [
      Row(children: [
        Expanded(child: Text('Subjects / exams to include', style: Theme.of(context).textTheme.titleSmall)),
        TextButton(
          onPressed: () => setState(
              () => allSelected ? examIds.clear() : examIds.addAll(exams.map((e) => e.id))),
          child: Text(allSelected ? 'None' : 'All'),
        ),
      ]),
      if (exams.isEmpty) const Text('No exams for this class yet.'),
      for (final e in exams) _examCheckbox(store, e),
    ];
  }

  Widget _examCheckbox(AppStore store, Exam e) {
    final checked = store.scriptsOf(e.id).where((s) => s.grades.isNotEmpty).length;
    return CheckboxListTile(
      value: examIds.contains(e.id),
      onChanged: (v) => setState(() => v == true ? examIds.add(e.id) : examIds.remove(e.id)),
      title: Text('${e.subject} – ${e.title}'),
      subtitle: Text('${e.date} · ${fmtMarks(e.maxMarks)} marks · $checked sheets checked'),
    );
  }

  List<Widget> _layoutOptions() => [
        Text('Layout', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Students in rows, subjects in columns')),
            ButtonSegment(value: true, label: Text('Subjects in rows, students in columns')),
          ],
          selected: {subjectsAsRows},
          onSelectionChanged: (s) => setState(() => subjectsAsRows = s.first),
        ),
        SwitchListTile(
          value: questionSheets,
          onChanged: (v) => setState(() => questionSheets = v),
          title: const Text('Add question-wise marks and reasons'),
          subtitle: const Text('Two extra sheets per subject'),
        ),
        SwitchListTile(
          value: attendance,
          onChanged: (v) => setState(() => attendance = v),
          title: const Text('Add attendance sheet'),
        ),
      ];

  Future<void> _export(AppStore store, List<Exam> exams) async {
    final bytes = ExcelExporter(store).build(
      classId: classId!,
      exams: exams,
      subjectsAsRows: subjectsAsRows,
      includeQuestionSheets: questionSheets,
      includeAttendance: attendance,
    );
    final cls = store.classById(classId)!;
    final className = cls.section.isEmpty ? cls.name : '${cls.name}_${cls.section}';
    await saveOrShare(context, Uint8List.fromList(bytes),
        '${className}_marks_${todayIso()}.xlsx'.replaceAll(' ', '_'),
        mimeType: excelMimeType);
  }
}
