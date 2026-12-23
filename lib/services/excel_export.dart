// Excel (.xlsx) export of marks and attendance.
//
// Workbook layout:
//   "Marks Summary"  – one row per student, one column per subject/exam,
//                      plus Total, Max and Percentage (or transposed).
//   "<Subject> Qs"   – per-exam question-wise marks.
//   "<Subject> Why"  – per-exam reasons for every mark awarded.
//   "Attendance"     – one row per student, one column per day, with totals.

import 'package:excel/excel.dart' as xl;

import '../models/models.dart';
import 'store.dart';

/// The students, exams and results that go into one workbook.
class _ReportData {
  final ClassGroup? classGroup;
  final List<Student> students;
  final List<Exam> exams;

  /// Exam id -> student id -> that student's checked sheet.
  final Map<String, Map<String, AnswerScript>> _results;

  _ReportData(this.classGroup, this.students, this.exams, this._results);

  Map<String, AnswerScript> resultsOf(Exam exam) => _results[exam.id]!;

  /// The checked sheet of [student], or null if they were absent.
  AnswerScript? result(Exam exam, Student student) => resultsOf(exam)[student.id];

  /// Marks over all exams; a missed exam counts as 0.
  double totalOf(Student student) => exams.fold(0.0, (sum, e) => sum + (result(e, student)?.total ?? 0));

  double get maxTotal => exams.fold(0.0, (sum, e) => sum + e.maxMarks);

  /// Subject name, with the exam name added when a subject has several exams.
  String title(Exam exam) {
    final subject = exam.subject.toLowerCase();
    final sameSubject = exams.where((e) => e.subject.toLowerCase() == subject).length;
    return sameSubject > 1 ? '${exam.subject} - ${exam.title}' : exam.subject;
  }
}

/// Writes marks and attendance to an Excel workbook.
class ExcelExporter {
  final AppStore store;
  ExcelExporter(this.store);

  static final _header = xl.CellStyle(
    bold: true,
    backgroundColorHex: xl.ExcelColor.fromHexString('FFDDEBF7'),
    horizontalAlign: xl.HorizontalAlign.Center,
  );
  static final _bold = xl.CellStyle(bold: true);

  /// Text cell.
  xl.CellValue _t(String s) => xl.TextCellValue(s);
  /// Number cell: whole numbers without decimals, others with at most two.
  xl.CellValue _n(double v) => v == v.roundToDouble()
      ? xl.IntCellValue(v.toInt())
      : xl.DoubleCellValue(double.parse(v.toStringAsFixed(2)));

  /// "AB" (absent) when there is no checked sheet.
  xl.CellValue _marks(AnswerScript? script) => script == null ? _t('AB') : _n(script.total);

  double _percent(num part, num whole) => whole == 0 ? 0 : part * 100 / whole;

  /// Appends a row, optionally styled.
  void _row(xl.Sheet sheet, List<xl.CellValue?> cells, {xl.CellStyle? style}) {
    sheet.appendRow(cells);
    if (style == null) return;
    final r = sheet.maxRows - 1;
    for (var c = 0; c < cells.length; c++) {
      sheet
          .cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r))
          .cellStyle = style;
    }
  }

  final _usedNames = <String>{};

  /// A valid, unused sheet name: Excel allows 31 characters, forbids
  /// `[]:*?/\` and ignores upper / lower case when comparing names.
  String _sheetName(String raw) {
    var n = raw.replaceAll(RegExp(r'[\[\]:*?/\\]'), ' ').trim();
    if (n.length > 31) n = n.substring(0, 31);
    var candidate = n;
    var i = 2;
    while (_usedNames.contains(candidate.toLowerCase())) {
      final suffix = ' ($i)';
      candidate = (n.length + suffix.length > 31
              ? n.substring(0, 31 - suffix.length)
              : n) +
          suffix;
      i++;
    }
    _usedNames.add(candidate.toLowerCase());
    return candidate;
  }

  /// The newest checked sheet of every student for an exam.
  Map<String, AnswerScript> _resultsByStudent(Exam exam) {
    final newest = <String, AnswerScript>{};
    for (final script in store.scriptsOf(exam.id).where((s) => s.isChecked && s.studentId != null)) {
      final previous = newest[script.studentId!];
      if (previous == null || script.updatedAt > previous.updatedAt) {
        newest[script.studentId!] = script;
      }
    }
    return newest;
  }

  /// Builds the workbook and returns the .xlsx file contents.
  ///
  /// [subjectsAsRows] transposes the summary: subjects in rows, students in
  /// columns. [fromDate] and [toDate] (yyyy-mm-dd) limit the attendance sheet.
  List<int> build({
    required String classId,
    required List<Exam> exams,
    bool subjectsAsRows = false,
    bool includeQuestionSheets = true,
    bool includeAttendance = true,
    String? fromDate,
    String? toDate,
  }) {
    _usedNames.clear();
    final data = _ReportData(
      store.classById(classId),
      store.studentsOf(classId),
      exams,
      {for (final e in exams) e.id: _resultsByStudent(e)},
    );

    final excel = xl.Excel.createExcel();
    final summaryName = _sheetName('Marks Summary');
    excel.rename(excel.getDefaultSheet()!, summaryName);
    final summary = excel[summaryName];
    _addSummaryTitle(summary, data);
    if (subjectsAsRows) {
      _addSummaryBySubject(summary, data);
    } else {
      _addSummaryByStudent(summary, data);
    }

    if (includeQuestionSheets) {
      for (final e in exams) {
        _addQuestionSheet(excel[_sheetName('${data.title(e)} Qs')], e, data);
        _addReasonSheet(excel[_sheetName('${data.title(e)} Why')], e, data);
      }
    }

    if (includeAttendance) {
      final sessions = store.attendanceOf(classId).where((a) => _isBetween(a.date, fromDate, toDate)).toList();
      if (sessions.isNotEmpty) {
        _addAttendanceSheet(excel[_sheetName('Attendance')], sessions, data.students);
      }
    }

    excel.setDefaultSheet(summaryName);
    return excel.encode()!;
  }

  /// Dates are yyyy-mm-dd, so comparing them as text gives calendar order.
  static bool _isBetween(String date, String? from, String? to) =>
      (from == null || date.compareTo(from) >= 0) && (to == null || date.compareTo(to) <= 0);

  void _addSummaryTitle(xl.Sheet sheet, _ReportData data) {
    final school = store.settings.schoolName;
    final cls = data.classGroup;
    final title = '${school.isEmpty ? '' : '$school – '}Class: ${cls?.name ?? ''} ${cls?.section ?? ''}';
    _row(sheet, [_t(title.trim())], style: _bold);
    // The library skips rows without cells, so a blank row needs an empty one.
    _row(sheet, [_t('')]);
  }

  /// Summary with one row per student and one column per subject.
  void _addSummaryByStudent(xl.Sheet sheet, _ReportData data) {
    _row(sheet, [
      _t('Roll No'),
      _t('Student Name'),
      for (final e in data.exams) _t('${data.title(e)} (/${_fmt(e.maxMarks)})'),
      _t('Total'),
      _t('Max'),
      _t('Percentage'),
    ], style: _header);
    for (final s in data.students) {
      final total = data.totalOf(s);
      _row(sheet, [
        _t(s.rollNo),
        _t(s.name),
        for (final e in data.exams) _marks(data.result(e, s)),
        _n(total),
        _n(data.maxTotal),
        _n(_percent(total, data.maxTotal)),
      ]);
    }
    _row(sheet, [
      _t(''),
      _t('Class average'),
      for (final e in data.exams) _average(data.resultsOf(e).values),
    ], style: _bold);

    sheet.setColumnWidth(1, 28);
    for (var c = 2; c < data.exams.length + 5; c++) {
      sheet.setColumnWidth(c, 18);
    }
  }

  xl.CellValue _average(Iterable<AnswerScript> scripts) {
    if (scripts.isEmpty) return _t('-');
    return _n(scripts.fold(0.0, (sum, r) => sum + r.total) / scripts.length);
  }

  /// Summary with one row per subject and one column per student.
  void _addSummaryBySubject(xl.Sheet sheet, _ReportData data) {
    _row(sheet, [
      _t('Subject'),
      _t('Max'),
      for (final s in data.students) _t('${s.rollNo} ${s.name}'.trimLeft()),
    ], style: _header);
    for (final e in data.exams) {
      _row(sheet, [
        _t(data.title(e)),
        _n(e.maxMarks),
        for (final s in data.students) _marks(data.result(e, s)),
      ]);
    }
    _row(sheet, [
      _t('Total'),
      _n(data.maxTotal),
      for (final s in data.students) _n(data.totalOf(s)),
    ], style: _bold);
    _row(sheet, [
      _t('Percentage'),
      _t(''),
      for (final s in data.students) _n(_percent(data.totalOf(s), data.maxTotal)),
    ], style: _bold);

    sheet.setColumnWidth(0, 28);
    for (var c = 2; c < data.students.length + 2; c++) {
      sheet.setColumnWidth(c, 16);
    }
  }

  /// Marks for every question of one exam.
  void _addQuestionSheet(xl.Sheet sheet, Exam exam, _ReportData data) {
    _row(sheet, [_t('${exam.subject} – ${exam.title} (${exam.date})')], style: _bold);
    _row(sheet, [
      _t('Roll No'),
      _t('Student Name'),
      for (final q in exam.rubric) _t('Q${q.number} (/${_fmt(q.maxMarks)})'),
      _t('Total (/${_fmt(exam.maxMarks)})'),
      _t('Percentage'),
      _t('Status'),
      _t('Overall feedback'),
    ], style: _header);
    for (final s in data.students) {
      _row(sheet, [_t(s.rollNo), _t(s.name), ..._questionCells(exam, data.result(exam, s))]);
    }
    sheet.setColumnWidth(1, 28);
  }

  List<xl.CellValue> _questionCells(Exam exam, AnswerScript? script) {
    if (script == null) {
      return [for (final _ in exam.rubric) _t(''), _t('AB')];
    }
    final awarded = {for (final g in script.grades) g.number: g.awarded};
    return [
      for (final q in exam.rubric) awarded.containsKey(q.number) ? _n(awarded[q.number]!) : _t(''),
      _n(script.total),
      _n(_percent(script.total, exam.maxMarks)),
      _t(script.status == ScriptStatus.needsReview ? 'Needs review' : 'Graded'),
      _t(script.overallFeedback),
    ];
  }

  /// The reason for every mark of one exam, one row per student and question.
  void _addReasonSheet(xl.Sheet sheet, Exam exam, _ReportData data) {
    _row(sheet, [
      _t('Roll No'),
      _t('Student Name'),
      _t('Question'),
      _t('Marks'),
      _t('Max'),
      _t('Reason for marks'),
    ], style: _header);
    for (final s in data.students) {
      for (final g in data.result(exam, s)?.grades ?? const <QuestionGrade>[]) {
        _row(sheet, [
          _t(s.rollNo),
          _t(s.name),
          _t(g.number),
          _n(g.awarded),
          _n(g.maxMarks),
          _t(g.reason),
        ]);
      }
    }
    sheet.setColumnWidth(1, 28);
    sheet.setColumnWidth(5, 90);
  }

  /// One row per student and one column per day, with totals.
  void _addAttendanceSheet(xl.Sheet sheet, List<AttendanceSession> sessions, List<Student> students) {
    _row(sheet, [
      _t('Roll No'),
      _t('Student Name'),
      for (final a in sessions) _t(a.date),
      _t('Present'),
      _t('Days'),
      _t('Attendance %'),
    ], style: _header);
    for (final s in students) {
      // Days without an entry for this student don't count against them.
      final marks = [for (final a in sessions) a.marks[s.id]];
      final days = marks.nonNulls.length;
      final present = marks.nonNulls.where((m) => m.countsAsPresent).length;
      _row(sheet, [
        _t(s.rollNo),
        _t(s.name),
        for (final m in marks) _t(m?.code ?? '-'),
        xl.IntCellValue(present),
        xl.IntCellValue(days),
        _n(_percent(present, days)),
      ]);
    }
    sheet.setColumnWidth(1, 28);
  }
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
