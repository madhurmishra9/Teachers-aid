// PDF output: marked answer sheets (marks + reasons written in the margin
// next to each answer) and printable question papers / answer keys.

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/models.dart';
import 'store.dart';

/// A photo made ready for the PDF: upright, resized and JPEG-encoded.
class _Prepared {
  final Uint8List bytes;
  final int width, height;
  _Prepared(this.bytes, this.width, this.height);
}

/// Runs in a background isolate. Returns null if [bytes] is not an image.
_Prepared? _prepare(Uint8List bytes) {
  try {
    var image = img.decodeImage(bytes);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    if (max(image.width, image.height) > 1800) {
      image = image.width >= image.height
          ? img.copyResize(image, width: 1800)
          : img.copyResize(image, height: 1800);
    }
    return _Prepared(Uint8List.fromList(img.encodeJpg(image, quality: 80)),
        image.width, image.height);
  } catch (_) {
    return null;
  }
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Creates the PDFs that teachers print or hand back to students.
class PdfExporter {
  final AppStore store;
  PdfExporter(this.store);

  static pw.ThemeData? _theme;

  /// Unicode fonts (Latin + Devanagari) so names and reasons in any of these
  /// scripts print correctly. Falls back to the built-in font if missing.
  static Future<pw.Document> _newDoc() async {
    if (_theme == null) {
      try {
        Future<pw.Font> load(String f) async =>
            pw.Font.ttf(await rootBundle.load('assets/fonts/$f'));
        final base = await load('NotoSans-Regular.ttf');
        final bold = await load('NotoSans-Bold.ttf');
        final deva = await load('NotoSansDevanagari-Regular.ttf');
        _theme = pw.ThemeData.withFont(base: base, bold: bold, fontFallback: [deva]);
      } catch (_) {
        _theme = pw.ThemeData();
      }
    }
    return pw.Document(theme: _theme);
  }

  static const _red = PdfColor.fromInt(0xFFD32F2F);

  /// The answer sheet with marks written beside each answer, a total stamp
  /// on the first page and a final page listing every mark with its reason.
  Future<Uint8List> markedScript(Exam exam, AnswerScript script) =>
      markedScripts(exam, [script]);

  /// Several marked answer sheets in one PDF (e.g. a whole class).
  Future<Uint8List> markedScripts(Exam exam, List<AnswerScript> scripts) async {
    final doc = await _newDoc();
    for (final s in scripts) {
      await _addScript(doc, exam, s);
    }
    return doc.save();
  }

  /// Size of a marked page in points: the photo, then a margin for the notes.
  static const _photoWidth = 560.0;
  static const _marginWidth = 170.0;

  static pw.TextStyle _boldText([double? size]) => pw.TextStyle(fontSize: size, fontWeight: pw.FontWeight.bold);

  static pw.TextStyle _redText(double size) =>
      pw.TextStyle(color: _red, fontSize: size, fontWeight: pw.FontWeight.bold);

  Future<void> _addScript(pw.Document doc, Exam exam, AnswerScript script) async {
    for (final (i, file) in script.pageFiles.indexed) {
      final photo = await _loadPhoto(file);
      if (photo == null) continue;
      final grades = script.grades.where((g) => g.page == i + 1).toList()
        ..sort((a, b) => a.yPosition.compareTo(b.yPosition));
      final stamp = i == 0 ? _totalStamp(exam, script) : null;
      doc.addPage(_markedPage(photo, grades, stamp));
    }
    doc.addPage(_summaryPage(exam, script));
  }

  /// Null for PDFs, unreadable images and photos not on this device yet.
  Future<_Prepared?> _loadPhoto(String name) async {
    final file = store.mediaFile(name);
    if (name.toLowerCase().endsWith('.pdf') || !await file.exists()) return null;
    return compute(_prepare, await file.readAsBytes());
  }

  /// One photographed page with the notes in the margin beside the answers.
  pw.Page _markedPage(_Prepared photo, List<QuestionGrade> grades, pw.Widget? stamp) {
    final height = _photoWidth * photo.height / photo.width;
    final pageHeight = max(height, 200.0);
    return pw.Page(
      pageFormat: PdfPageFormat(_photoWidth + _marginWidth, pageHeight),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Stack(children: [
        pw.Positioned(
          left: 0,
          top: 0,
          child: pw.Image(pw.MemoryImage(photo.bytes), width: _photoWidth, height: height),
        ),
        pw.Positioned(
          left: _photoWidth,
          top: 0,
          child: pw.Container(width: 1, height: pageHeight, color: _red),
        ),
        ..._marginNotes(grades, height),
        ?stamp,
      ]),
    );
  }

  /// Marks and reasons beside each answer, plus a symbol at the answer itself.
  /// [grades] must be sorted from top to bottom.
  List<pw.Widget> _marginNotes(List<QuestionGrade> grades, double height) {
    final notes = <pw.Widget>[];
    var lastBottom = -1.0;
    for (final g in grades) {
      final reason = g.reason.length > 140 ? '${g.reason.substring(0, 137)}…' : g.reason;
      // Estimated: a 16 pt heading plus 9 pt for every line of 32 characters.
      final noteHeight = 16 + (reason.length / 32).ceil() * 9.0;
      // Start beside the answer, or below the previous note if that overlaps.
      final top = max(g.yPosition * height, lastBottom + 4);
      lastBottom = top + noteHeight;
      notes
        ..add(pw.Positioned(
          left: _photoWidth + 6,
          top: min(top, max(0, height - noteHeight)), // stay on the page
          child: _marginNote(g, reason),
        ))
        ..add(pw.Positioned(
          left: _photoWidth - 26,
          top: g.yPosition * height,
          child: pw.Text(_answerSymbol(g), style: _redText(14)),
        ));
    }
    return notes;
  }

  pw.Widget _marginNote(QuestionGrade g, String reason) => pw.SizedBox(
        width: _marginWidth - 12,
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Q${g.number}:  ${_fmt(g.awarded)} / ${_fmt(g.maxMarks)}', style: _redText(11)),
            pw.Text(reason, style: const pw.TextStyle(color: _red, fontSize: 7.5)),
          ],
        ),
      );

  /// Full marks, no marks or part marks.
  static String _answerSymbol(QuestionGrade g) {
    if (g.awarded >= g.maxMarks) return 'OK';
    return g.awarded == 0 ? 'X' : '~';
  }

  /// The boxed total in the top corner of the first page.
  pw.Widget _totalStamp(Exam exam, AnswerScript script) => pw.Positioned(
        right: _marginWidth + 10,
        top: 10,
        child: pw.Container(
          padding: const pw.EdgeInsets.all(6),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: _red, width: 2),
            color: PdfColors.white,
          ),
          child: pw.Text('${_fmt(script.total)} / ${_fmt(exam.maxMarks)}', style: _redText(20)),
        ),
      );

  /// Last page: the student, the total and every mark with its reason.
  pw.Page _summaryPage(Exam exam, AnswerScript script) {
    final percent = exam.maxMarks == 0 ? '0' : (script.total * 100 / exam.maxMarks).toStringAsFixed(1);
    return pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (_) => [
        pw.Text('${exam.subject} – ${exam.title}', style: _boldText(16)),
        pw.SizedBox(height: 4),
        pw.Text('Student: ${_studentLabel(script)}'),
        pw.Text('Total: ${_fmt(script.total)} / ${_fmt(exam.maxMarks)}  ($percent%)', style: _boldText()),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: ['Q', 'Marks', 'Reason'],
          columnWidths: {
            0: const pw.FixedColumnWidth(40),
            1: const pw.FixedColumnWidth(60),
            2: const pw.FlexColumnWidth(),
          },
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerStyle: _boldText(10),
          data: [
            for (final g in script.grades)
              [g.number, '${_fmt(g.awarded)} / ${_fmt(g.maxMarks)}', g.reason],
          ],
        ),
        if (script.overallFeedback.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.Text('Overall feedback', style: _boldText()),
          pw.Text(script.overallFeedback),
        ],
      ],
    );
  }

  /// Name and roll number, or the name read from an unmatched sheet.
  String _studentLabel(AnswerScript script) {
    final student = store.studentById(script.studentId);
    if (student == null) {
      return script.detectedName.isEmpty ? 'Unknown student' : script.detectedName;
    }
    return student.rollNo.isEmpty ? student.name : '${student.name}   Roll: ${student.rollNo}';
  }

  /// Printable question paper, optionally followed by the answer key.
  Future<Uint8List> questionPaper(QuestionPaper p, {bool withAnswers = false}) async {
    final doc = await _newDoc();
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(40),
      header: (ctx) => _paperRunningHeader(ctx, p),
      build: (_) => [
        ..._paperHeading(p),
        for (final s in p.sections) ..._paperSection(s),
        if (withAnswers) ..._answerKey(p),
      ],
    ));
    return doc.save();
  }

  /// Subject and page number, from the second page on.
  pw.Widget _paperRunningHeader(pw.Context ctx, QuestionPaper p) {
    if (ctx.pageNumber == 1) return pw.SizedBox();
    return pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('${p.subject} – page ${ctx.pageNumber}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey)),
    );
  }

  /// School, title, time and marks, and the general instructions.
  List<pw.Widget> _paperHeading(QuestionPaper p) {
    final school = store.settings.schoolName;
    return [
      if (school.isNotEmpty) pw.Center(child: pw.Text(school, style: _boldText(14))),
      pw.Center(child: pw.Text(p.title, style: _boldText(16))),
      pw.SizedBox(height: 4),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('Subject: ${p.subject}${p.gradeLevel.isEmpty ? '' : '   Class: ${p.gradeLevel}'}'),
        pw.Text('Time: ${p.durationMinutes} min    Max. marks: ${_fmt(p.totalMarks)}'),
      ]),
      pw.Divider(),
      pw.Text('Name: ______________________    Roll No: __________'),
      pw.SizedBox(height: 8),
      if (p.generalInstructions.isNotEmpty) ...[
        pw.Text('General instructions', style: _boldText()),
        pw.Text(p.generalInstructions, style: const pw.TextStyle(fontSize: 10)),
        pw.SizedBox(height: 8),
      ],
    ];
  }

  List<pw.Widget> _paperSection(PaperSection s) => [
        pw.SizedBox(height: 6),
        pw.Text(s.title, style: _boldText(13)),
        if (s.instructions.isNotEmpty)
          pw.Text(s.instructions, style: pw.TextStyle(fontSize: 9, fontStyle: pw.FontStyle.italic)),
        pw.SizedBox(height: 4),
        for (final q in s.questions) _paperQuestion(q),
      ];

  pw.Widget _paperQuestion(PaperQuestion q) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 6),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: 28, child: pw.Text('${q.number}.')),
            pw.Expanded(child: pw.Text(q.text)),
            pw.SizedBox(width: 8),
            pw.Text('[${_fmt(q.marks)}]'),
          ]),
          if (q.options.isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(left: 28, top: 2),
              child: pw.Wrap(spacing: 18, runSpacing: 2, children: [
                for (final (i, option) in q.options.indexed) pw.Text('(${optionLetter(i)}) $option'),
              ]),
            ),
        ]),
      );

  /// Starts on a new page, so the question paper can be printed on its own.
  List<pw.Widget> _answerKey(QuestionPaper p) => [
        pw.NewPage(),
        pw.Text('Answer key and marking scheme', style: _boldText(15)),
        pw.SizedBox(height: 6),
        for (final s in p.sections)
          for (final q in s.questions) _answerKeyEntry(q),
      ];

  pw.Widget _answerKeyEntry(PaperQuestion q) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 6),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('Q${q.number}  [${_fmt(q.marks)} marks]', style: _boldText()),
          pw.Text('Answer: ${q.answer}', style: const pw.TextStyle(fontSize: 10)),
          if (q.markingCriteria.isNotEmpty)
            pw.Text('Marking: ${q.markingCriteria}',
                style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
        ]),
      );
}
