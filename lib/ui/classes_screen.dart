import 'dart:convert';

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/store.dart';
import 'common.dart';
import 'shell_actions.dart';

class ClassesScreen extends StatelessWidget {
  const ClassesScreen({super.key});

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
                for (final c in classes)
                  ListTile(
                    leading: CircleAvatar(child: Text(c.name.isEmpty ? '?' : c.name[0])),
                    title: Text('${c.name}${c.section.isEmpty ? '' : ' – ${c.section}'}'),
                    subtitle: Text('${store.studentsOf(c.id).length} students · '
                        '${store.attendanceFor(c.id, todayIso()) == null ? 'attendance not taken today' : 'attendance taken today'}'),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v == 'edit') _editClass(context, store, c);
                        if (v == 'delete' &&
                            await confirm(context, 'Delete class?',
                                'This removes ${c.name} and its students from all synced devices.')) {
                          store.deleteClass(c);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('Rename')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                    onTap: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => ClassDetailScreen(classId: c.id))),
                  ),
              ],
            ),
    );
  }
}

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
          title: Text('${cls.name}${cls.section.isEmpty ? '' : ' – ${cls.section}'}'),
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

class StudentsTab extends StatelessWidget {
  final String classId;
  const StudentsTab({super.key, required this.classId});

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

  /// Accepts lines like "12, Asha Verma", "12 [tab] Asha Verma" or just "Asha Verma".
  int _importLines(AppStore store, Iterable<List<String>> rows) {
    var n = 0;
    for (var cells in rows) {
      cells = cells.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
      if (cells.isEmpty) continue;
      String roll = '', name;
      if (cells.length >= 2) {
        if (RegExp(r'^\d+[A-Za-z]?$').hasMatch(cells[0])) {
          roll = cells[0];
          name = cells[1];
        } else if (RegExp(r'^\d+[A-Za-z]?$').hasMatch(cells[1])) {
          roll = cells[1];
          name = cells[0];
        } else {
          name = cells[0];
        }
      } else {
        name = cells[0];
      }
      final lower = name.toLowerCase();
      if (lower == 'name' || lower == 'student name' || lower == 'student') continue;
      store.upsertStudent(Student(classId: classId, name: name, rollNo: roll));
      n++;
    }
    return n;
  }

  Future<void> _paste(BuildContext context, AppStore store) async {
    final text = await promptText(context, 'Paste student list',
        hint: 'One student per line:\n1, Asha Verma\n2, Rahul Singh', maxLines: 10);
    if (text == null) return;
    final n = _importLines(store, const LineSplitter().convert(text).map((l) => l.split(RegExp(r'[,\t;]'))));
    if (context.mounted) showSnack(context, 'Added $n students');
  }

  Future<void> _importFile(BuildContext context, AppStore store) async {
    final f = await FilePicker.pickFile(
        type: FileType.custom, allowedExtensions: ['xlsx', 'csv', 'txt']);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    int n;
    if ((f.extension ?? '').toLowerCase() == 'xlsx') {
      final book = xl.Excel.decodeBytes(bytes);
      final sheet = book.tables.values.first;
      n = _importLines(store, sheet.rows.map((r) => r.map((c) {
            final v = c?.value;
            return v == null ? '' : v.toString();
          }).toList()));
    } else {
      n = _importLines(store,
          const LineSplitter().convert(utf8.decode(bytes, allowMalformed: true)).map((l) => l.split(RegExp(r'[,\t;]'))));
    }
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
                  itemBuilder: (_, i) {
                    final s = students[i];
                    return ListTile(
                      leading: CircleAvatar(child: Text(s.rollNo.isEmpty ? '–' : s.rollNo,
                          style: const TextStyle(fontSize: 12))),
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
                  },
                ),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Attendance
// ---------------------------------------------------------------------------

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

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final students = store.studentsOf(widget.classId);
    final session = store.attendanceFor(widget.classId, date);
    final present = session == null
        ? 0
        : students.where((s) => session.marks[s.id]?.countsAsPresent == true).length;

    void setMark(Student s, AttendanceStatus st) {
      final a = store.attendanceFor(widget.classId, date) ??
          AttendanceSession(classId: widget.classId, date: date);
      a.marks[s.id] = st;
      store.upsertAttendance(a);
    }

    void markAll(AttendanceStatus st) {
      final a = store.attendanceFor(widget.classId, date) ??
          AttendanceSession(classId: widget.classId, date: date);
      for (final s in students) {
        a.marks[s.id] = st;
      }
      store.upsertAttendance(a);
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.calendar_today),
            label: Text(date),
            onPressed: () async {
              final d = await showDatePicker(
                context: context,
                initialDate: DateTime.parse(date),
                firstDate: DateTime(2000),
                lastDate: DateTime.now().add(const Duration(days: 365)),
              );
              if (d != null) setState(() => date = d.toIso8601String().substring(0, 10));
            },
          ),
          FilledButton.tonal(
              onPressed: students.isEmpty ? null : () => markAll(AttendanceStatus.present),
              child: const Text('All present')),
          Text(session == null ? 'Not taken yet' : 'Present: $present / ${students.length}'),
        ]),
      ),
      const Divider(height: 1),
      Expanded(
        child: students.isEmpty
            ? const EmptyState(
                icon: Icons.person_outline,
                title: 'No students in this class',
                message: 'Add students in the Students tab first.')
            : ListView.builder(
                itemCount: students.length,
                itemBuilder: (_, i) {
                  final s = students[i];
                  final st = session?.marks[s.id];
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: _color(context, st),
                      foregroundColor: Colors.white,
                      child: Text(st?.code ?? '?'),
                    ),
                    title: Text(s.name),
                    subtitle: s.rollNo.isEmpty ? null : Text('Roll ${s.rollNo}'),
                    // Tap the row to toggle present/absent quickly.
                    onTap: () => setMark(
                        s, st == AttendanceStatus.present ? AttendanceStatus.absent : AttendanceStatus.present),
                    trailing: SegmentedButton<AttendanceStatus>(
                      showSelectedIcon: false,
                      emptySelectionAllowed: true,
                      segments: [
                        for (final v in AttendanceStatus.values)
                          ButtonSegment(value: v, label: Text(v.code), tooltip: v.label),
                      ],
                      selected: st == null ? {} : {st},
                      onSelectionChanged: (sel) {
                        if (sel.isNotEmpty) setMark(s, sel.first);
                      },
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}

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
          Builder(builder: (context) {
            var days = 0, present = 0;
            for (final a in sessions) {
              final m = a.marks[s.id];
              if (m == null) continue;
              days++;
              if (m.countsAsPresent) present++;
            }
            final pct = days == 0 ? 0.0 : present / days;
            return ListTile(
              title: Text(s.name),
              subtitle: LinearProgressIndicator(
                value: pct,
                color: pct < 0.75 ? Theme.of(context).colorScheme.error : null,
              ),
              trailing: Text('${(pct * 100).toStringAsFixed(0)}%  ($present/$days)'),
            );
          }),
      ],
    );
  }
}
