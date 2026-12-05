// AI paper checking:
//  1. buildRubric(): reads the question paper + answer key (photos, PDFs or
//     typed text) and produces a per-question marking scheme the teacher can
//     review and edit.
//  2. gradeScript(): grades one student's answer sheet against that scheme,
//     returning marks per question with the reason for every mark.
//  3. BatchGrader: grades hundreds of answer sheets with a bounded number of
//     parallel requests, retries and live progress.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'ai_engine.dart';
import 'store.dart';

const _rubricSchema = {
  'type': 'object',
  'properties': {
    'questions': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'number': {'type': 'string'},
          'question': {'type': 'string'},
          'max_marks': {'type': 'number'},
          'model_answer': {'type': 'string'},
          'marking_criteria': {'type': 'string'},
        },
        'required': [
          'number',
          'question',
          'max_marks',
          'model_answer',
          'marking_criteria'
        ],
        'additionalProperties': false,
      },
    },
    'notes': {'type': 'string'},
  },
  'required': ['questions', 'notes'],
  'additionalProperties': false,
};

const _gradeSchema = {
  'type': 'object',
  'properties': {
    'student_name': {'type': 'string'},
    'roll_number': {'type': 'string'},
    'matched_student_id': {'type': 'string'},
    'questions': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'number': {'type': 'string'},
          'awarded': {'type': 'number'},
          'max_marks': {'type': 'number'},
          'student_answer_summary': {'type': 'string'},
          'reason': {'type': 'string'},
          'page': {'type': 'integer'},
          'y_position': {'type': 'number'},
        },
        'required': [
          'number',
          'awarded',
          'max_marks',
          'student_answer_summary',
          'reason',
          'page',
          'y_position'
        ],
        'additionalProperties': false,
      },
    },
    'overall_feedback': {'type': 'string'},
    'needs_review': {'type': 'boolean'},
    'review_note': {'type': 'string'},
  },
  'required': [
    'student_name',
    'roll_number',
    'matched_student_id',
    'questions',
    'overall_feedback',
    'needs_review',
    'review_note'
  ],
  'additionalProperties': false,
};

class GradingService {
  final AppStore store;
  GradingService(this.store);

  AiClient _client() => createAiClient(store.settings);

  Future<List<ContentPart>> _filesAsParts(List<String> files, [AiClient? client]) async {
    final parts = <ContentPart>[];
    for (final f in files) {
      final file = store.mediaFile(f);
      if (!await file.exists()) {
        throw AiException(
            'File "$f" is not on this device yet. Sync with the device that '
            'captured it first.');
      }
      if (client != null && !client.supportsPdf && mediaTypeFor(f) == 'application/pdf') {
        throw AiException('"$f" is a PDF. The local model can only read images – add photos '
            'of the pages instead, or switch to the online model in Settings.');
      }
      parts.add(await preparePart(await file.readAsBytes(), f));
    }
    return parts;
  }

  /// Reads the question paper and answer key and returns a marking scheme.
  Future<List<RubricQuestion>> buildRubric(Exam exam) async {
    final client = _client();
    try {
      final user = <ContentPart>[];
      if (exam.questionPaperFiles.isNotEmpty) {
        user.add(ContentPart.text('QUESTION PAPER (all pages follow):'));
        user.addAll(await _filesAsParts(exam.questionPaperFiles, client));
      }
      if (exam.answerKeyFiles.isNotEmpty) {
        user.add(ContentPart.text('ANSWER KEY / MARKING SCHEME (all pages follow):'));
        user.addAll(await _filesAsParts(exam.answerKeyFiles, client));
      }
      if (exam.answerKeyText.trim().isNotEmpty) {
        user.add(ContentPart.text(
            'ANSWER KEY / NOTES TYPED BY THE TEACHER:\n${exam.answerKeyText}'));
      }
      if (user.isEmpty) {
        throw AiException(
            'Add the question paper and/or the answer key first.');
      }
      user.add(ContentPart.text(
          'Build the marking scheme for this ${exam.subject} exam '
          '("${exam.title}"). List every question and sub-question that is '
          'marked separately, in paper order, with the marks printed on the '
          'paper. Use the answer key where given; where it is missing, write '
          'the correct model answer yourself. In marking_criteria explain how '
          'part marks are earned (key points, steps, keywords, units). If '
          'there is a choice ("attempt any 4"), say so in notes and in the '
          'criteria of the affected questions.'));

      final res = await client.structured(
        system: [
          ContentPart.text(
              'You are an experienced school examiner preparing a precise '
              'marking scheme that other examiners will follow. Transcribe '
              'question numbers exactly as printed (e.g. "1", "2(a)", "Q5 ii").'),
        ],
        user: user,
        schema: _rubricSchema,
      );
      final questions = (res['questions'] as List? ?? []).whereType<Map>().toList();
      if (questions.isEmpty) {
        throw AiException('No questions were found. Check that the question paper pages are clear.');
      }
      return questions
          .map((q) => RubricQuestion(
                number: '${q['number'] ?? ''}',
                question: '${q['question'] ?? ''}',
                maxMarks: asDouble(q['max_marks']),
                modelAnswer: '${q['model_answer'] ?? ''}',
                markingCriteria: '${q['marking_criteria'] ?? ''}',
              ))
          .toList();
    } finally {
      client.close();
    }
  }

  String _rubricText(Exam exam) {
    final b = StringBuffer();
    for (final q in exam.rubric) {
      b.writeln('### Question ${q.number}  [max ${_fmt(q.maxMarks)} marks]');
      if (q.question.isNotEmpty) b.writeln('Question: ${q.question}');
      if (q.modelAnswer.isNotEmpty) b.writeln('Model answer: ${q.modelAnswer}');
      if (q.markingCriteria.isNotEmpty) {
        b.writeln('Marking criteria: ${q.markingCriteria}');
      }
      b.writeln();
    }
    return b.toString();
  }

  /// The system prompt is identical for every answer sheet of an exam, so it
  /// is cached by the API: grading hundreds of sheets only pays full price
  /// for the marking scheme once.
  List<ContentPart> _gradingSystem(Exam exam, List<Student> roster) {
    final rosterText = roster.isEmpty
        ? '(no class list available)'
        : roster
            .map((s) => '${s.id} | roll: ${s.rollNo.isEmpty ? '-' : s.rollNo} | ${s.name}')
            .join('\n');
    return [
      ContentPart.text(
        'You are a fair, careful and consistent examiner grading handwritten '
        'or printed answer sheets for the subject "${exam.subject}" '
        '(exam: "${exam.title}", total ${_fmt(exam.maxMarks)} marks).\n\n'
        'Rules:\n'
        '- Grade strictly against the marking scheme below. Give part marks '
        'exactly as the marking criteria allow; never exceed a question\'s '
        'maximum marks.\n'
        '- Return one entry for EVERY question in the marking scheme, in the '
        'same order and with the same number. An unattempted question gets 0 '
        'with reason "Not attempted".\n'
        '- In "reason", explain to the student and teacher why these marks '
        'were given: what was correct, what was missing or wrong, and where '
        'marks were deducted. Be specific and concise (1–3 sentences).\n'
        '- Accept answers that are correct but worded differently from the '
        'model answer. Do not penalise handwriting or spelling unless the '
        'subject or the teacher\'s instructions require it.\n'
        '- "page" is the 1-based page number of the answer sheet images where '
        'the answer appears (0 if not attempted) and "y_position" is the '
        'vertical position of the start of that answer on the page, from 0.0 '
        '(top) to 1.0 (bottom).\n'
        '- Read the student\'s name and roll number from the sheet if written. '
        'If they match someone in the class list, put that student\'s id in '
        'matched_student_id, otherwise leave it empty. Never guess.\n'
        '- Set needs_review to true if any page is unreadable, pages seem '
        'missing, the sheet belongs to a different exam, or you are unsure '
        'about any mark, and explain in review_note.\n'
        '${exam.gradingInstructions.trim().isEmpty ? '' : '\nTeacher\'s instructions: ${exam.gradingInstructions.trim()}\n'}'
        '\nCLASS LIST (id | roll | name):\n$rosterText\n\n'
        'MARKING SCHEME:\n${_rubricText(exam)}',
        cache: true,
      ),
    ];
  }

  /// Grades a single answer sheet and stores the result on [script].
  Future<void> gradeScript(Exam exam, AnswerScript script,
      {AiClient? client}) async {
    final own = client == null;
    final c = client ?? _client();
    try {
      if (exam.rubric.isEmpty) {
        throw AiException(
            'This exam has no marking scheme yet. Build it from the question '
            'paper and answer key first.');
      }
      if (script.pageFiles.isEmpty) {
        throw AiException('This answer sheet has no pages.');
      }
      final roster = store.studentsOf(exam.classId);
      final user = <ContentPart>[];
      for (var i = 0; i < script.pageFiles.length; i++) {
        user.add(ContentPart.text('Answer sheet page ${i + 1}:'));
        user.addAll(await _filesAsParts([script.pageFiles[i]], c));
      }
      user.add(ContentPart.text(
          'Grade this answer sheet (${script.pageFiles.length} page(s)) '
          'against the marking scheme.'));

      final res = await c.structured(
        system: _gradingSystem(exam, roster),
        user: user,
        schema: _gradeSchema,
      );

      // Normalise: keep scheme order, clamp marks, fill in anything missing.
      final returned = (res['questions'] as List? ?? []).whereType<Map>().toList();
      final byNumber = <String, Map>{};
      for (final q in returned) {
        byNumber[_norm('${q['number']}')] = q;
      }
      final grades = <QuestionGrade>[];
      final usedKeys = <String>{};
      for (var i = 0; i < exam.rubric.length; i++) {
        final rq = exam.rubric[i];
        var q = byNumber[_norm(rq.number)];
        if (q != null) {
          usedKeys.add(_norm(rq.number));
        } else if (i < returned.length) {
          final cand = returned[i];
          if (!usedKeys.contains(_norm('${cand['number']}'))) q = cand;
        }
        final awarded = q == null
            ? 0.0
            : asDouble(q['awarded']).clamp(0.0, rq.maxMarks);
        grades.add(QuestionGrade(
          number: rq.number,
          awarded: awarded.toDouble(),
          maxMarks: rq.maxMarks,
          reason: q == null
              ? 'The grader returned no result for this question – please check.'
              : '${q['reason'] ?? ''}',
          studentAnswerSummary: '${q?['student_answer_summary'] ?? ''}',
          page: asDouble(q?['page']).toInt(),
          yPosition: asDouble(q?['y_position']).clamp(0.0, 1.0),
        ));
      }

      script
        ..grades = grades
        ..detectedName = '${res['student_name'] ?? ''}'
        ..detectedRoll = '${res['roll_number'] ?? ''}'
        ..overallFeedback = '${res['overall_feedback'] ?? ''}'
        ..error = ''
        ..teacherEdited = false;

      final matched = '${res['matched_student_id'] ?? ''}';
      script.studentId ??= roster.any((s) => s.id == matched)
          ? matched
          : _matchStudent(roster, script.detectedName, script.detectedRoll);
      final missing = grades.any((g) => g.reason.startsWith('The grader returned no'));
      script.status = (res['needs_review'] == true || missing || script.studentId == null)
          ? ScriptStatus.needsReview
          : ScriptStatus.graded;
      if (res['needs_review'] == true && (res['review_note'] ?? '').isNotEmpty) {
        script.error = 'Review: ${res['review_note']}';
      } else if (script.studentId == null) {
        script.error = 'Review: could not match this sheet to a student.';
      }
    } finally {
      if (own) c.close();
    }
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '').replaceFirst(RegExp(r'^q'), '');

  /// Fallback matching by roll number, then by name similarity.
  static String? _matchStudent(List<Student> roster, String name, String roll) {
    final r = roll.trim().toLowerCase();
    if (r.isNotEmpty) {
      for (final s in roster) {
        if (s.rollNo.trim().toLowerCase() == r) return s.id;
      }
    }
    final n = _nameKey(name);
    if (n.isEmpty) return null;
    String? best;
    var bestScore = 0.0;
    for (final s in roster) {
      final score = _similarity(n, _nameKey(s.name));
      if (score > bestScore) {
        bestScore = score;
        best = s.id;
      }
    }
    return bestScore >= 0.8 ? best : null;
  }

  static String _nameKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z ]'), ' ').split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty).join(' ');

  static double _similarity(String a, String b) {
    if (a == b) return 1;
    if (a.isEmpty || b.isEmpty) return 0;
    final d = _levenshtein(a, b);
    return 1 - d / (a.length > b.length ? a.length : b.length);
  }

  static int _levenshtein(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost]
            .reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return prev[b.length];
  }
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Grades many answer sheets with a bounded number of parallel requests.
class BatchGrader extends ChangeNotifier {
  final AppStore store;
  final GradingService service;
  BatchGrader(this.store) : service = GradingService(store);

  String? examId;
  int total = 0;
  int done = 0;
  int failed = 0;
  bool running = false;
  bool _cancel = false;
  final List<String> log = [];

  Future<void> run(Exam exam, {bool regradeAll = false}) async {
    if (running) return;
    final queue = store
        .scriptsOf(exam.id)
        .where((s) =>
            regradeAll ||
            s.status == ScriptStatus.pending ||
            s.status == ScriptStatus.failed)
        .where((s) => !s.teacherEdited || regradeAll)
        .toList();
    examId = exam.id;
    total = queue.length;
    done = 0;
    failed = 0;
    running = true;
    _cancel = false;
    log.clear();
    notifyListeners();

    final client = createAiClient(store.settings);
    var index = 0;
    Future<void> worker() async {
      while (!_cancel) {
        if (index >= queue.length) return;
        final script = queue[index++];
        script.status = ScriptStatus.grading;
        store.changed();
        try {
          await service.gradeScript(exam, script, client: client);
        } catch (e) {
          script
            ..status = ScriptStatus.failed
            ..error = '$e';
          failed++;
          log.add('${script.detectedName.isEmpty ? 'Sheet' : script.detectedName}: $e');
          // A bad key or missing scheme will fail every sheet – stop early.
          if (e is AiException && (e.status == 401 || e.status == 403)) {
            _cancel = true;
          }
        }
        done++;
        store.upsertScript(script);
        notifyListeners();
      }
    }

    final workers = aiConcurrency(store.settings);
    await Future.wait(List.generate(workers, (_) => worker()));
    for (final s in queue.where((s) => s.status == ScriptStatus.grading)) {
      s.status = ScriptStatus.pending;
    }
    client.close();
    running = false;
    store.changed();
    notifyListeners();
  }

  void cancel() {
    _cancel = true;
    notifyListeners();
  }
}
