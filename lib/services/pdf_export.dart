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

class _Prepared {
  final Uint8List bytes;
  final int width, height;
  _Prepared(this.bytes, this.width, this.height);
}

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

  Future<void> _addScript(pw.Document doc, Exam exam, AnswerScript script) async {
    final student = store.studentById(script.studentId);
    final name = student?.name ?? (script.detectedName.isEmpty ? 'Unknown student' : script.detectedName);
    const pageWidth = 560.0;
    const margin = 170.0;

    for (var i = 0; i < script.pageFiles.length; i++) {
      final f = store.mediaFile(script.pageFiles[i]);
      if (!await f.exists()) continue;
      final raw = await f.readAsBytes();
      if (script.pageFiles[i].toLowerCase().endsWith('.pdf')) continue;
      final p = await compute(_prepare, raw);
      if (p == null) continue;
      final height = pageWidth * p.height / p.width;
      final onPage = script.grades.where((g) => g.page == i + 1).toList()
        ..sort((a, b) => a.yPosition.compareTo(b.yPosition));

      // Spread notes so they don't overlap.
      final notes = <pw.Widget>[];
      var lastBottom = -1.0;
      for (final g in onPage) {
        var top = g.yPosition * height;
        if (top < lastBottom + 4) top = lastBottom + 4;
        final reason = g.reason.length > 140 ? '${g.reason.substring(0, 137)}…' : g.reason;
        final estHeight = 16 + (reason.length / 32).ceil() * 9.0;
        lastBottom = top + estHeight;
        notes.add(pw.Positioned(
          left: pageWidth + 6,
          top: min(top, max(0, height - estHeight)),
          child: pw.SizedBox(
            width: margin - 12,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('Q${g.number}:  ${_fmt(g.awarded)} / ${_fmt(g.maxMarks)}',
                    style: pw.TextStyle(color: _red, fontWeight: pw.FontWeight.bold, fontSize: 11)),
                pw.Text(reason, style: const pw.TextStyle(color: _red, fontSize: 7.5)),
              ],
            ),
          ),
        ));
        // Tick / cross mark at the answer itself.
        notes.add(pw.Positioned(
          left: pageWidth - 26,
          top: g.yPosition * height,
          child: pw.Text(
            g.awarded >= g.maxMarks ? 'OK' : (g.awarded == 0 ? 'X' : '~'),
            style: pw.TextStyle(color: _red, fontSize: 14, fontWeight: pw.FontWeight.bold),
          ),
        ));
      }

      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(pageWidth + margin, max(height, 200)),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Stack(children: [
          pw.Positioned(
            left: 0,
            top: 0,
            child: pw.Image(pw.MemoryImage(p.bytes), width: pageWidth, height: height),
          ),
          pw.Positioned(
            left: pageWidth,
            top: 0,
            child: pw.Container(width: 1, height: max(height, 200), color: _red),
          ),
          ...notes,
          if (i == 0)
            pw.Positioned(
              right: margin + 10,
              top: 10,
              child: pw.Container(
                padding: const pw.EdgeInsets.all(6),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: _red, width: 2),
                  color: PdfColors.white,
                ),
                child: pw.Text('${_fmt(script.total)} / ${_fmt(exam.maxMarks)}',
                    style: pw.TextStyle(color: _red, fontSize: 20, fontWeight: pw.FontWeight.bold)),
              ),
            ),
        ]),
      ));
    }

    // Summary page with all marks and reasons.
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (_) => [
        pw.Text('${exam.subject} – ${exam.title}',
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text('Student: $name${student?.rollNo.isNotEmpty == true ? '   Roll: ${student!.rollNo}' : ''}'),
        pw.Text('Total: ${_fmt(script.total)} / ${_fmt(exam.maxMarks)}  '
            '(${exam.maxMarks == 0 ? 0 : (script.total * 100 / exam.maxMarks).toStringAsFixed(1)}%)',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: ['Q', 'Marks', 'Reason'],
          columnWidths: {
            0: const pw.FixedColumnWidth(40),
            1: const pw.FixedColumnWidth(60),
            2: const pw.FlexColumnWidth(),
          },
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerStyle: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
          data: [
            for (final g in script.grades)
              [g.number, '${_fmt(g.awarded)} / ${_fmt(g.maxMarks)}', g.reason],
          ],
        ),
        if (script.overallFeedback.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.Text('Overall feedback', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Text(script.overallFeedback),
        ],
      ],
    ));
  }

  /// Printable question paper, optionally followed by the answer key.
  Future<Uint8List> questionPaper(QuestionPaper p, {bool withAnswers = false}) async {
    final doc = await _newDoc();
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(40),
      header: (ctx) => ctx.pageNumber == 1
          ? pw.SizedBox()
          : pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text('${p.subject} – page ${ctx.pageNumber}',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey))),
      build: (_) => [
        if (store.settings.schoolName.isNotEmpty)
          pw.Center(
              child: pw.Text(store.settings.schoolName,
                  style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold))),
        pw.Center(
            child: pw.Text(p.title,
                style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold))),
        pw.SizedBox(height: 4),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text('Subject: ${p.subject}${p.gradeLevel.isEmpty ? '' : '   Class: ${p.gradeLevel}'}'),
          pw.Text('Time: ${p.durationMinutes} min    Max. marks: ${_fmt(p.totalMarks)}'),
        ]),
        pw.Divider(),
        pw.Text('Name: ______________________    Roll No: __________'),
        pw.SizedBox(height: 8),
        if (p.generalInstructions.isNotEmpty) ...[
          pw.Text('General instructions', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Text(p.generalInstructions, style: const pw.TextStyle(fontSize: 10)),
          pw.SizedBox(height: 8),
        ],
        for (final s in p.sections) ...[
          pw.SizedBox(height: 6),
          pw.Text(s.title, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
          if (s.instructions.isNotEmpty)
            pw.Text(s.instructions,
                style: pw.TextStyle(fontSize: 9, fontStyle: pw.FontStyle.italic)),
          pw.SizedBox(height: 4),
          for (final q in s.questions)
            pw.Padding(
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
                      for (var i = 0; i < q.options.length; i++)
                        pw.Text('(${String.fromCharCode(97 + i)}) ${q.options[i]}'),
                    ]),
                  ),
              ]),
            ),
        ],
        if (withAnswers) ...[
          pw.NewPage(),
          pw.Text('Answer key and marking scheme',
              style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          for (final s in p.sections)
            for (final q in s.questions)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 6),
                child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text('Q${q.number}  [${_fmt(q.marks)} marks]',
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                  pw.Text('Answer: ${q.answer}', style: const pw.TextStyle(fontSize: 10)),
                  if (q.markingCriteria.isNotEmpty)
                    pw.Text('Marking: ${q.markingCriteria}',
                        style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
                ]),
              ),
        ],
      ],
    ));
    return doc.save();
  }
}
