// AI paper checking:
//  1. buildRubric(): reads the question paper + answer key (photos, PDFs or
//     typed text) and produces a per-question marking scheme the teacher can
//     review and edit.
//  2. gradeScript(): grades one student's answer sheet against that scheme,
//     returning marks per question with the reason for every mark.
//  3. BatchGrader: grades hundreds of answer sheets with a bounded number of
//     parallel requests, retries and live progress.

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'ai_engine.dart';
import 'store.dart';

/// Reply format for reading a question paper and answer key.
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

/// Reply format for checking one answer sheet.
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

/// Turns question papers into marking schemes and answer sheets into marks.
class GradingService {
  final AppStore store;
  GradingService(this.store);

  AiClient _client() => createAiClient(store.settings);

  /// Loads stored photos / PDFs in the form that [client] can read.
  Future<List<ContentPart>> _filesAsParts(List<String> files, AiClient client) async => [
        for (final f in files) await _fileAsPart(f, client),
      ];

  Future<ContentPart> _fileAsPart(String name, AiClient client) async {
    final file = store.mediaFile(name);
    if (!await file.exists()) {
      throw AiException(
          'File "$name" is not on this device yet. Sync with the device that '
          'captured it first.');
    }
    if (!client.supportsPdf && mediaTypeFor(name) == 'application/pdf') {
      throw AiException('"$name" is a PDF. The local model can only read images – add photos '
          'of the pages instead, or switch to the online model in Settings.');
    }
    return preparePart(await file.readAsBytes(), name);
  }

  /// Reads the question paper and answer key and returns a marking scheme.
  Future<List<RubricQuestion>> buildRubric(Exam exam) async {
    final client = _client();
    try {
      final material = await _rubricMaterial(exam, client);
      if (material.isEmpty) {
        throw AiException('Add the question paper and/or the answer key first.');
      }
      final res = await client.structured(
        system: [
          ContentPart.text(
              'You are an experienced school examiner preparing a precise '
              'marking scheme that other examiners will follow. Transcribe '
              'question numbers exactly as printed (e.g. "1", "2(a)", "Q5 ii").'),
        ],
        user: [
          ...material,
          ContentPart.text(
              'Build the marking scheme for this ${exam.subject} exam '
              '("${exam.title}"). List every question and sub-question that is '
              'marked separately, in paper order, with the marks printed on the '
              'paper. Use the answer key where given; where it is missing, write '
              'the correct model answer yourself. In marking_criteria explain how '
              'part marks are earned (key points, steps, keywords, units). If '
              'there is a choice ("attempt any 4"), say so in notes and in the '
              'criteria of the affected questions.'),
        ],
        schema: _rubricSchema,
      );
      final questions = _questionsIn(res);
      if (questions.isEmpty) {
        throw AiException('No questions were found. Check that the question paper pages are clear.');
      }
      return questions.map(_rubricQuestion).toList();
    } finally {
      client.close();
    }
  }

  /// Everything the teacher supplied: question paper, answer key and notes.
  Future<List<ContentPart>> _rubricMaterial(Exam exam, AiClient client) async => [
        if (exam.questionPaperFiles.isNotEmpty) ...[
          ContentPart.text('QUESTION PAPER (all pages follow):'),
          ...await _filesAsParts(exam.questionPaperFiles, client),
        ],
        if (exam.answerKeyFiles.isNotEmpty) ...[
          ContentPart.text('ANSWER KEY / MARKING SCHEME (all pages follow):'),
          ...await _filesAsParts(exam.answerKeyFiles, client),
        ],
        if (exam.answerKeyText.trim().isNotEmpty)
          ContentPart.text('ANSWER KEY / NOTES TYPED BY THE TEACHER:\n${exam.answerKeyText}'),
      ];

  /// The "questions" list of a reply; tolerates a missing or malformed list.
  static List<Map> _questionsIn(Map<String, dynamic> reply) =>
      (reply['questions'] as List? ?? []).whereType<Map>().toList();

  static RubricQuestion _rubricQuestion(Map q) => RubricQuestion(
        number: '${q['number'] ?? ''}',
        question: '${q['question'] ?? ''}',
        maxMarks: asDouble(q['max_marks']),
        modelAnswer: '${q['model_answer'] ?? ''}',
        markingCriteria: '${q['marking_criteria'] ?? ''}',
      );

  /// The marking scheme as text for the grading prompt.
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
    final instructions = exam.gradingInstructions.trim();
    final instructionsText = instructions.isEmpty ? '' : '\nTeacher\'s instructions: $instructions\n';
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
        '$instructionsText'
        '\nCLASS LIST (id | roll | name):\n$rosterText\n\n'
        'MARKING SCHEME:\n${_rubricText(exam)}',
        cache: true,
      ),
    ];
  }

  /// Grades a single answer sheet and stores the result on [script].
  ///
  /// Pass [client] to reuse one connection for many sheets; the caller then
  /// closes it.
  Future<void> gradeScript(Exam exam, AnswerScript script, {AiClient? client}) async {
    final c = client ?? _client();
    try {
      _checkCanGrade(exam, script);
      final roster = store.studentsOf(exam.classId);
      final reply = await c.structured(
        system: _gradingSystem(exam, roster),
        user: await _answerSheetParts(script, c),
        schema: _gradeSchema,
      );
      _applyReply(script, reply, exam, roster);
    } finally {
      if (client == null) c.close();
    }
  }

  static void _checkCanGrade(Exam exam, AnswerScript script) {
    if (exam.rubric.isEmpty) {
      throw AiException(
          'This exam has no marking scheme yet. Build it from the question '
          'paper and answer key first.');
    }
    if (script.pageFiles.isEmpty) {
      throw AiException('This answer sheet has no pages.');
    }
  }

  /// The pages of one student's sheet, each labelled with its page number so
  /// that the model can say where every answer is.
  Future<List<ContentPart>> _answerSheetParts(AnswerScript script, AiClient client) async => [
        for (final (i, file) in script.pageFiles.indexed) ...[
          ContentPart.text('Answer sheet page ${i + 1}:'),
          await _fileAsPart(file, client),
        ],
        ContentPart.text('Grade this answer sheet (${script.pageFiles.length} page(s)) '
            'against the marking scheme.'),
      ];

  /// Copies the model's reply onto [script]: marks, student and status.
  static void _applyReply(
      AnswerScript script, Map<String, dynamic> reply, Exam exam, List<Student> roster) {
    final answers = _pairWithRubric(exam.rubric, _questionsIn(reply));
    script
      ..grades = [
        for (final (i, question) in exam.rubric.indexed) _toGrade(question, answers[i]),
      ]
      ..detectedName = '${reply['student_name'] ?? ''}'
      ..detectedRoll = '${reply['roll_number'] ?? ''}'
      ..overallFeedback = '${reply['overall_feedback'] ?? ''}'
      ..teacherEdited = false;

    // Keep a student the teacher (or an earlier check) already assigned.
    script.studentId ??= _findStudent(roster, script, '${reply['matched_student_id'] ?? ''}');

    final modelUnsure = reply['needs_review'] == true;
    final unmatched = script.studentId == null;
    final incomplete = answers.contains(null);
    script
      ..status = modelUnsure || unmatched || incomplete ? ScriptStatus.needsReview : ScriptStatus.graded
      ..error = _reviewMessage(
          note: modelUnsure ? '${reply['review_note'] ?? ''}' : '', unmatched: unmatched);
  }

  /// Why the teacher should look at this sheet, or '' if there is no message.
  static String _reviewMessage({required String note, required bool unmatched}) {
    if (note.isNotEmpty) return 'Review: $note';
    if (unmatched) return 'Review: could not match this sheet to a student.';
    return '';
  }

  /// Finds the model's answer for every question of the marking scheme, in
  /// scheme order. Null means that the model returned nothing for it.
  static List<Map?> _pairWithRubric(List<RubricQuestion> rubric, List<Map> returned) {
    final byNumber = {for (final q in returned) _norm('${q['number']}'): q};
    final used = <String>{};
    final answers = <Map?>[];
    for (final (i, question) in rubric.indexed) {
      final key = _norm(question.number);
      var answer = byNumber[key];
      if (answer != null) {
        used.add(key);
      } else if (i < returned.length && !used.contains(_norm('${returned[i]['number']}'))) {
        // The number was written differently (e.g. "ii" for "2"): fall back to
        // the answer at the same position, unless it was already used.
        answer = returned[i];
      }
      answers.add(answer);
    }
    return answers;
  }

  /// Converts one returned answer, keeping the marks within the allowed range.
  static QuestionGrade _toGrade(RubricQuestion question, Map? answer) {
    if (answer == null) {
      return QuestionGrade(
        number: question.number,
        awarded: 0,
        maxMarks: question.maxMarks,
        reason: 'The grader returned no result for this question – please check.',
      );
    }
    return QuestionGrade(
      number: question.number,
      awarded: asDouble(answer['awarded']).clamp(0.0, question.maxMarks).toDouble(),
      maxMarks: question.maxMarks,
      reason: '${answer['reason'] ?? ''}',
      studentAnswerSummary: '${answer['student_answer_summary'] ?? ''}',
      page: asDouble(answer['page']).toInt(),
      yPosition: asDouble(answer['y_position']).clamp(0.0, 1.0),
    );
  }

  /// Uses the student id chosen by the model if it is real, otherwise matches
  /// the name and roll number read from the sheet.
  static String? _findStudent(List<Student> roster, AnswerScript script, String matchedId) =>
      roster.any((s) => s.id == matchedId)
          ? matchedId
          : _matchStudent(roster, script.detectedName, script.detectedRoll);

  /// Makes question numbers comparable: "Q 2 (a)", "2(a)" and "2a" are equal.
  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '').replaceFirst(RegExp(r'^q'), '');

  /// Matches by roll number first, then by the most similar name.
  static String? _matchStudent(List<Student> roster, String name, String roll) =>
      _matchByRoll(roster, roll) ?? _matchByName(roster, name);

  static String? _matchByRoll(List<Student> roster, String roll) {
    final wanted = roll.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    for (final s in roster) {
      if (s.rollNo.trim().toLowerCase() == wanted) return s.id;
    }
    return null;
  }

  static String? _matchByName(List<Student> roster, String name) {
    final wanted = _nameKey(name);
    if (wanted.isEmpty) return null;
    String? best;
    var bestScore = 0.0;
    for (final s in roster) {
      final score = _similarity(wanted, _nameKey(s.name));
      if (score > bestScore) {
        bestScore = score;
        best = s.id;
      }
    }
    // Below 80% similarity a wrong match is likelier than a misread letter.
    return bestScore >= 0.8 ? best : null;
  }

  /// Lower-case letters and single spaces only, for comparing names.
  static String _nameKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z ]'), ' ').split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty).join(' ');

  /// 1 for equal names, 0 for completely different ones.
  static double _similarity(String a, String b) {
    if (a == b) return 1;
    if (a.isEmpty || b.isEmpty) return 0;
    final d = _levenshtein(a, b);
    return 1 - d / (a.length > b.length ? a.length : b.length);
  }

  /// Edit distance: how many letters must be added, removed or replaced to
  /// turn [a] into [b]. Only the previous row of the table is kept.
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

  /// Checks all waiting and failed sheets of [exam]. With [regradeAll] every
  /// sheet is checked again, including those edited by the teacher.
  Future<void> run(Exam exam, {bool regradeAll = false}) async {
    if (running) return;
    final sheets = store.scriptsOf(exam.id).where((s) => regradeAll || _isWaiting(s)).toList();
    _begin(exam.id, sheets.length);

    final client = createAiClient(store.settings);
    // All workers take sheets from the same queue until it is empty.
    final queue = Queue.of(sheets);
    Future<void> worker() async {
      while (!_cancel && queue.isNotEmpty) {
        await _gradeOne(exam, queue.removeFirst(), client);
      }
    }

    final workers = aiConcurrency(store.settings);
    await Future.wait(List.generate(workers, (_) => worker()));
    client.close();
    _finish(sheets);
  }

  static bool _isWaiting(AnswerScript s) =>
      !s.teacherEdited && (s.status == ScriptStatus.pending || s.status == ScriptStatus.failed);

  void _begin(String id, int sheetCount) {
    examId = id;
    total = sheetCount;
    done = 0;
    failed = 0;
    running = true;
    _cancel = false;
    log.clear();
    notifyListeners();
  }

  /// Checks one sheet. A failure is recorded on the sheet, so that the rest of
  /// the stack carries on.
  Future<void> _gradeOne(Exam exam, AnswerScript script, AiClient client) async {
    script.status = ScriptStatus.grading;
    store.changed();
    try {
      await service.gradeScript(exam, script, client: client);
    } catch (e) {
      _recordFailure(script, e);
    }
    done++;
    store.upsertScript(script);
    notifyListeners();
  }

  void _recordFailure(AnswerScript script, Object error) {
    script
      ..status = ScriptStatus.failed
      ..error = '$error';
    failed++;
    log.add('${script.detectedName.isEmpty ? 'Sheet' : script.detectedName}: $error');
    // A rejected API key will fail every sheet – stop early.
    if (error is AiException && (error.status == 401 || error.status == 403)) _cancel = true;
  }

  void _finish(List<AnswerScript> sheets) {
    // Safety net: no sheet may stay stuck in the "checking" state.
    for (final s in sheets.where((s) => s.status == ScriptStatus.grading)) {
      s.status = ScriptStatus.pending;
    }
    running = false;
    store.changed();
    notifyListeners();
  }

  /// Stops after the sheets that are being checked right now.
  void cancel() {
    _cancel = true;
    notifyListeners();
  }
}
