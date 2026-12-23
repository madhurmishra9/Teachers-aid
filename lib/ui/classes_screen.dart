import 'dart:convert';

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/store.dart';
import 'common.dart';
import 'shell_actions.dart';

/// List of classes, and creating, renaming and deleting them.
class ClassesScreen extends StatelessWidget {
  const ClassesScreen({super.key});

  /// Dialog for a new class, or for renaming [c].
  Future<void> _editClass(BuildContext context, AppStore store, [ClassGroup? c]) async {
    final name = TextEditingController(text: c?.name);
    final section = TextEditingController(text: c?.section);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(c == null ? 'New class' : 'Edit class'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Class name', hintText: 'e.g. Grade 8')),
          TextField(
              controller: section,
              decoration: const InputDecoration(labelText: 'Section (optional)', hintText: 'e.g. A')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    final cls = c ?? ClassGroup(name: '');
    cls
      ..name = name.text.trim()
      ..section = section.text.trim();
    store.upsertClass(cls);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final classes = store.classes;
    return Scaffold(
      appBar: AppBar(title: const Text('Classes & attendance'), actions: shellActions(context)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editClass(context, store),
        icon: const Icon(Icons.add),
        label: const Text('New class'),
      ),
      body: classes.isEmpty
          ? const EmptyState(
              icon: Icons.groups_outlined,
              title: 'No classes yet',
              message: 'Create a class, then add students by typing, pasting a list '
                  'or importing an Excel / CSV file.')
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final c in classes) _classTile(context, store, c),
              ],
            ),
    );
  }

  Widget _classTile(BuildContext context, AppStore store, ClassGroup c) {
    final takenToday = store.attendanceFor(c.id, todayIso()) != null;
    return ListTile(
      leading: CircleAvatar(child: Text(c.name.isEmpty ? '?' : c.name[0])),
      title: Text(c.label),
      subtitle: Text('${store.studentsOf(c.id).length} students · '
          '${takenToday ? 'attendance taken today' : 'attendance not taken today'}'),
      trailing: PopupMenuButton<String>(
        onSelected: (v) => v == 'edit' ? _editClass(context, store, c) : _deleteClass(context, store, c),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'edit', child: Text('Rename')),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => ClassDetailScreen(classId: c.id))),
    );
  }

  Future<void> _deleteClass(BuildContext context, AppStore store, ClassGroup c) async {
    final sure = await confirm(
        context, 'Delete class?', 'This removes ${c.name} and its students from all synced devices.');
    if (sure) store.deleteClass(c);
  }
}

/// One class: attendance, student list and attendance summary.
class ClassDetailScreen extends StatelessWidget {
  final String classId;
  const ClassDetailScreen({super.key, required this.classId});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final cls = store.classById(classId);
    if (cls == null) return const Scaffold(body: Center(child: Text('Class not found')));
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(cls.label),
          bottom: const TabBar(tabs: [
            Tab(text: 'Attendance', icon: Icon(Icons.how_to_reg)),
            Tab(text: 'Students', icon: Icon(Icons.people)),
            Tab(text: 'Summary', icon: Icon(Icons.insights)),
          ]),
        ),
        body: TabBarView(children: [
          AttendanceTab(classId: classId),
          StudentsTab(classId: classId),
          AttendanceSummaryTab(classId: classId),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Students
// ---------------------------------------------------------------------------

/// Student list of a class: add by hand, paste a list or import a file.
class StudentsTab extends StatelessWidget {
  final String classId;
  const StudentsTab({super.key, required this.classId});

  /// Dialog for a new student, or for changing [s].
  Future<void> _edit(BuildContext context, AppStore store, [Student? s]) async {
    final name = TextEditingController(text: s?.name);
    final roll = TextEditingController(text: s?.rollNo);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s == null ? 'Add student' : 'Edit student'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: roll, decoration: const InputDecoration(labelText: 'Roll number')),
          TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Full name')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    final st = s ?? Student(classId: classId, name: '');
    st
      ..name = name.text.trim()
      ..rollNo = roll.text.trim();
    store.upsertStudent(st);
  }

  static final _rollPattern = RegExp(r'^\d+[A-Za-z]?$'); // "12" or "12B"
  static const _headerNames = {'name', 'student name', 'student'};

  /// Adds one student per row and returns how many were added. Blank rows and
  /// a header row are skipped.
  int _importLines(AppStore store, Iterable<List<String>> rows) {
    var added = 0;
    for (final row in rows) {
      final student = _parseRow(row);
      if (student == null) continue;
      store.upsertStudent(student);
      added++;
    }
    return added;
  }

  /// Accepts "12, Asha Verma", "Asha Verma, 12" or just "Asha Verma".
  Student? _parseRow(List<String> row) {
    final cells = row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    if (cells.isEmpty) return null;
    // The roll number may be in the first or the second column.
    final rollIndex = cells.length < 2 ? -1 : cells.take(2).toList().indexWhere(_rollPattern.hasMatch);
    final name = cells[rollIndex == 0 ? 1 : 0];
    if (_headerNames.contains(name.toLowerCase())) return null;
    return Student(classId: classId, name: name, rollNo: rollIndex < 0 ? '' : cells[rollIndex]);
  }

  /// Splits pasted text or a CSV file into rows and cells.
  static Iterable<List<String>> _splitCsv(String text) =>
      const LineSplitter().convert(text).map((line) => line.split(RegExp(r'[,\t;]')));

  /// Reads the first sheet of an Excel file as text.
  static Iterable<List<String>> _readExcel(List<int> bytes) =>
      xl.Excel.decodeBytes(bytes).tables.values.first.rows
          .map((row) => [for (final cell in row) cell?.value?.toString() ?? '']);

  Future<void> _paste(BuildContext context, AppStore store) async {
    final text = await promptText(context, 'Paste student list',
        hint: 'One student per line:\n1, Asha Verma\n2, Rahul Singh', maxLines: 10);
    if (text == null) return;
    final n = _importLines(store, _splitCsv(text));
    if (context.mounted) showSnack(context, 'Added $n students');
  }

  Future<void> _importFile(BuildContext context, AppStore store) async {
    final f = await FilePicker.pickFile(
        type: FileType.custom, allowedExtensions: ['xlsx', 'csv', 'txt']);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    final isExcel = (f.extension ?? '').toLowerCase() == 'xlsx';
    final rows = isExcel ? _readExcel(bytes) : _splitCsv(utf8.decode(bytes, allowMalformed: true));
    final n = _importLines(store, rows);
    if (context.mounted) showSnack(context, 'Imported $n students');
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final students = store.studentsOf(classId);
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        onPressed: () => _edit(context, store),
        tooltip: 'Add student',
        child: const Icon(Icons.person_add),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
                onPressed: () => _paste(context, store),
                icon: const Icon(Icons.content_paste),
                label: const Text('Paste list')),
            OutlinedButton.icon(
                onPressed: () => _importFile(context, store),
                icon: const Icon(Icons.upload_file),
                label: const Text('Import Excel / CSV')),
          ]),
        ),
        Expanded(
          child: students.isEmpty
              ? const EmptyState(
                  icon: Icons.person_outline,
                  title: 'No students',
                  message: 'Add students one by one, paste a list, or import a spreadsheet '
                      'with roll numbers and names.')
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: students.length,
                  itemBuilder: (_, i) => _studentTile(context, store, students[i]),
                ),
        ),
      ]),
    );
  }

  Widget _studentTile(BuildContext context, AppStore store, Student s) => ListTile(
        leading: CircleAvatar(
            child: Text(s.rollNo.isEmpty ? '–' : s.rollNo, style: const TextStyle(fontSize: 12))),
        title: Text(s.name),
        onTap: () => _edit(context, store, s),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            if (await confirm(context, 'Remove student?', 'Remove ${s.name} from this class?')) {
              store.deleteStudent(s);
            }
          },
        ),
      );
}

// ---------------------------------------------------------------------------
// Attendance
// ---------------------------------------------------------------------------

/// Daily attendance register.
class AttendanceTab extends StatefulWidget {
  final String classId;
  const AttendanceTab({super.key, required this.classId});
  @override
  State<AttendanceTab> createState() => _AttendanceTabState();
}

class _AttendanceTabState extends State<AttendanceTab> {
  String date = todayIso();

  Color _color(BuildContext context, AttendanceStatus? s) {
    final c = Theme.of(context).colorScheme;
    return switch (s) {
      AttendanceStatus.present => Colors.green.shade600,
      AttendanceStatus.absent => c.error,
      AttendanceStatus.late => Colors.orange.shade700,
      AttendanceStatus.excused => Colors.blueGrey,
      null => c.outline,
    };
  }

  /// Sets the status of [students] on the selected date, starting a register
  /// for that day if there is none.
  void _mark(AppStore store, Iterable<Student> students, AttendanceStatus status) {
    final register = store.attendanceFor(widget.classId, date) ??
        AttendanceSession(classId: widget.classId, date: date);
    for (final s in students) {
      register.marks[s.id] = status;
    }
    store.upsertAttendance(register);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.parse(date),
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d != null) setState(() => date = d.toIso8601String().substring(0, 10));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final students = store.studentsOf(widget.classId);
    final register = store.attendanceFor(widget.classId, date);
    return Column(children: [
      _toolbar(store, students, register),
      const Divider(height: 1),
      Expanded(
        child: students.isEmpty
            ? const EmptyState(
                icon: Icons.person_outline,
                title: 'No students in this class',
                message: 'Add students in the Students tab first.')
            : ListView.builder(
                itemCount: students.length,
                itemBuilder: (_, i) => _attendanceTile(store, students[i], register?.marks[students[i].id]),
              ),
      ),
    ]);
  }

  /// Date, "All present" and the number of students present.
  Widget _toolbar(AppStore store, List<Student> students, AttendanceSession? register) {
    final present = students.where((s) => register?.marks[s.id]?.countsAsPresent == true).length;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton.icon(
          icon: const Icon(Icons.calendar_today),
          label: Text(date),
          onPressed: _pickDate,
        ),
        FilledButton.tonal(
            onPressed: students.isEmpty ? null : () => _mark(store, students, AttendanceStatus.present),
            child: const Text('All present')),
        Text(register == null ? 'Not taken yet' : 'Present: $present / ${students.length}'),
      ]),
    );
  }

  Widget _attendanceTile(AppStore store, Student s, AttendanceStatus? status) {
    final toggled =
        status == AttendanceStatus.present ? AttendanceStatus.absent : AttendanceStatus.present;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: _color(context, status),
        foregroundColor: Colors.white,
        child: Text(status?.code ?? '?'),
      ),
      title: Text(s.name),
      subtitle: s.rollNo.isEmpty ? null : Text('Roll ${s.rollNo}'),
      // Tap the row to switch between present and absent quickly.
      onTap: () => _mark(store, [s], toggled),
      trailing: SegmentedButton<AttendanceStatus>(
        showSelectedIcon: false,
        emptySelectionAllowed: true,
        segments: [
          for (final v in AttendanceStatus.values)
            ButtonSegment(value: v, label: Text(v.code), tooltip: v.label),
        ],
        selected: {?status},
        onSelectionChanged: (selection) {
          if (selection.isNotEmpty) _mark(store, [s], selection.first);
        },
      ),
    );
  }
}

/// Attendance percentage per student over all recorded days.
class AttendanceSummaryTab extends StatelessWidget {
  final String classId;
  const AttendanceSummaryTab({super.key, required this.classId});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final students = store.studentsOf(classId);
    final sessions = store.attendanceOf(classId);
    if (sessions.isEmpty) {
      return const EmptyState(
          icon: Icons.insights_outlined,
          title: 'No attendance yet',
          message: 'Attendance percentages appear here once you start taking attendance.');
    }
    return ListView(
      children: [
        ListTile(title: Text('${sessions.length} day(s) recorded, ${sessions.first.date} to ${sessions.last.date}')),
        for (final s in students)
          _summaryTile(context, s, [for (final a in sessions) ?a.marks[s.id]]),
      ],
    );
  }

  /// [marks] holds the days on which the student was marked at all.
  Widget _summaryTile(BuildContext context, Student s, List<AttendanceStatus> marks) {
    final present = marks.where((m) => m.countsAsPresent).length;
    final share = marks.isEmpty ? 0.0 : present / marks.length;
    return ListTile(
      title: Text(s.name),
      subtitle: LinearProgressIndicator(
        value: share,
        // Highlight students below 75%, a common minimum for sitting exams.
        color: share < 0.75 ? Theme.of(context).colorScheme.error : null,
      ),
      trailing: Text('${(share * 100).toStringAsFixed(0)}%  ($present/${marks.length})'),
    );
  }
}
