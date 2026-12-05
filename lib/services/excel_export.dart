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

class ExcelExporter {
  final AppStore store;
  ExcelExporter(this.store);

  static final _header = xl.CellStyle(
    bold: true,
    backgroundColorHex: xl.ExcelColor.fromHexString('FFDDEBF7'),
    horizontalAlign: xl.HorizontalAlign.Center,
  );
  static final _bold = xl.CellStyle(bold: true);

  xl.CellValue _t(String s) => xl.TextCellValue(s);
  xl.CellValue _n(double v) => v == v.roundToDouble()
      ? xl.IntCellValue(v.toInt())
      : xl.DoubleCellValue(double.parse(v.toStringAsFixed(2)));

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

  /// Best graded script per student for an exam.
  Map<String, AnswerScript> _resultsByStudent(Exam exam) {
    final out = <String, AnswerScript>{};
    for (final s in store.scriptsOf(exam.id)) {
      if (s.studentId == null) continue;
      if (s.status != ScriptStatus.graded && s.status != ScriptStatus.needsReview) {
        continue;
      }
      final prev = out[s.studentId!];
      if (prev == null || s.updatedAt > prev.updatedAt) out[s.studentId!] = s;
    }
    return out;
  }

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
    final excel = xl.Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet()!;
    final students = store.studentsOf(classId);
    final cls = store.classById(classId);

    // Column titles: subject name, disambiguated when a subject has several exams.
    final subjectCount = <String, int>{};
    for (final e in exams) {
      subjectCount[e.subject.toLowerCase()] =
          (subjectCount[e.subject.toLowerCase()] ?? 0) + 1;
    }
    String title(Exam e) => (subjectCount[e.subject.toLowerCase()] ?? 0) > 1
        ? '${e.subject} - ${e.title}'
        : e.subject;
    final results = {for (final e in exams) e.id: _resultsByStudent(e)};

    // ---- Summary -----------------------------------------------------------
    final summaryName = _sheetName('Marks Summary');
    excel.rename(defaultSheet, summaryName);
    final summary = excel[summaryName];
    _row(summary, [
      _t('${store.settings.schoolName.isEmpty ? '' : '${store.settings.schoolName} – '}'
          'Class: ${cls?.name ?? ''} ${cls?.section ?? ''}'.trim())
    ], style: _bold);
    _row(summary, [_t('')]);

    if (!subjectsAsRows) {
      _row(summary, [
        _t('Roll No'),
        _t('Student Name'),
        for (final e in exams) _t('${title(e)} (/${_fmt(e.maxMarks)})'),
        _t('Total'),
        _t('Max'),
        _t('Percentage'),
      ], style: _header);
      for (final s in students) {
        double total = 0, max = 0;
        final cells = <xl.CellValue?>[_t(s.rollNo), _t(s.name)];
        for (final e in exams) {
          final r = results[e.id]![s.id];
          if (r == null) {
            cells.add(_t('AB'));
          } else {
            cells.add(_n(r.total));
            total += r.total;
          }
          max += e.maxMarks;
        }
        cells
          ..add(_n(total))
          ..add(_n(max))
          ..add(_n(max == 0 ? 0 : total * 100 / max));
        _row(summary, cells);
      }
      // Class average row
      final avg = <xl.CellValue?>[_t(''), _t('Class average')];
      for (final e in exams) {
        final vals = results[e.id]!.values.map((r) => r.total).toList();
        avg.add(vals.isEmpty ? _t('-') : _n(vals.reduce((a, b) => a + b) / vals.length));
      }
      _row(summary, avg, style: _bold);
      summary.setColumnWidth(1, 28);
      for (var c = 2; c < exams.length + 5; c++) {
        summary.setColumnWidth(c, 18);
      }
    } else {
      _row(summary, [
        _t('Subject'),
        _t('Max'),
        for (final s in students) _t('${s.rollNo.isEmpty ? '' : '${s.rollNo} '}${s.name}'),
      ], style: _header);
      for (final e in exams) {
        _row(summary, [
          _t(title(e)),
          _n(e.maxMarks),
          for (final s in students)
            results[e.id]![s.id] == null ? _t('AB') : _n(results[e.id]![s.id]!.total),
        ]);
      }
      final totals = <xl.CellValue?>[_t('Total'), _n(exams.fold(0.0, (a, e) => a + e.maxMarks))];
      final pct = <xl.CellValue?>[_t('Percentage'), _t('')];
      final maxAll = exams.fold(0.0, (a, e) => a + e.maxMarks);
      for (final s in students) {
        final t = exams.fold(0.0, (a, e) => a + (results[e.id]![s.id]?.total ?? 0));
        totals.add(_n(t));
        pct.add(_n(maxAll == 0 ? 0 : t * 100 / maxAll));
      }
      _row(summary, totals, style: _bold);
      _row(summary, pct, style: _bold);
      summary.setColumnWidth(0, 28);
      for (var c = 2; c < students.length + 2; c++) {
        summary.setColumnWidth(c, 16);
      }
    }

    // ---- Per-exam detail sheets -------------------------------------------
    if (includeQuestionSheets) {
      for (final e in exams) {
        final qs = excel[_sheetName('${title(e)} Qs')];
        _row(qs, [_t('${e.subject} – ${e.title} (${e.date})')], style: _bold);
        _row(qs, [
          _t('Roll No'),
          _t('Student Name'),
          for (final q in e.rubric) _t('Q${q.number} (/${_fmt(q.maxMarks)})'),
          _t('Total (/${_fmt(e.maxMarks)})'),
          _t('Percentage'),
          _t('Status'),
          _t('Overall feedback'),
        ], style: _header);
        final why = excel[_sheetName('${title(e)} Why')];
        _row(why, [
          _t('Roll No'),
          _t('Student Name'),
          _t('Question'),
          _t('Marks'),
          _t('Max'),
          _t('Reason for marks'),
        ], style: _header);
        for (final s in students) {
          final r = results[e.id]![s.id];
          if (r == null) {
            _row(qs, [_t(s.rollNo), _t(s.name), for (final _ in e.rubric) _t(''), _t('AB')]);
            continue;
          }
          final byNum = {for (final g in r.grades) g.number: g};
          _row(qs, [
            _t(s.rollNo),
            _t(s.name),
            for (final q in e.rubric)
              byNum[q.number] == null ? _t('') : _n(byNum[q.number]!.awarded),
            _n(r.total),
            _n(e.maxMarks == 0 ? 0 : r.total * 100 / e.maxMarks),
            _t(r.status == ScriptStatus.needsReview ? 'Needs review' : 'Graded'),
            _t(r.overallFeedback),
          ]);
          for (final g in r.grades) {
            _row(why, [
              _t(s.rollNo),
              _t(s.name),
              _t(g.number),
              _n(g.awarded),
              _n(g.maxMarks),
              _t(g.reason),
            ]);
          }
        }
        qs.setColumnWidth(1, 28);
        why.setColumnWidth(1, 28);
        why.setColumnWidth(5, 90);
      }
    }

    // ---- Attendance --------------------------------------------------------
    if (includeAttendance) {
      final sessions = store.attendanceOf(classId).where((a) =>
          (fromDate == null || a.date.compareTo(fromDate) >= 0) &&
          (toDate == null || a.date.compareTo(toDate) <= 0)).toList();
      if (sessions.isNotEmpty) {
        final att = excel[_sheetName('Attendance')];
        _row(att, [
          _t('Roll No'),
          _t('Student Name'),
          for (final a in sessions) _t(a.date),
          _t('Present'),
          _t('Days'),
          _t('Attendance %'),
        ], style: _header);
        for (final s in students) {
          var present = 0, days = 0;
          final cells = <xl.CellValue?>[_t(s.rollNo), _t(s.name)];
          for (final a in sessions) {
            final m = a.marks[s.id];
            cells.add(_t(m?.code ?? '-'));
            if (m != null) {
              days++;
              if (m.countsAsPresent) present++;
            }
          }
          cells
            ..add(xl.IntCellValue(present))
            ..add(xl.IntCellValue(days))
            ..add(_n(days == 0 ? 0 : present * 100 / days));
          _row(att, cells);
        }
        att.setColumnWidth(1, 28);
      }
    }

    excel.setDefaultSheet(summaryName);
    return excel.encode()!;
  }
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
