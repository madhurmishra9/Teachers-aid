// Core data model for Teacher's Aid.
//
// Every record carries an `id`, an `updatedAt` timestamp (ms since epoch) and a
// `deleted` tombstone flag. That is all the sync layer needs to merge data from
// several devices: for each id, the copy with the newest `updatedAt` wins.

import 'dart:convert';
import 'dart:math';

/// Current time in milliseconds, used for `updatedAt`.
int nowMs() => DateTime.now().millisecondsSinceEpoch;

final _rand = Random.secure();

/// Unique id. It starts with the creation time, so ids sort by age, and ends
/// with random digits, so devices never create the same one.
String newId() {
  final b = List<int>.generate(12, (_) => _rand.nextInt(256));
  return '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${b.map((e) => e.toRadixString(16).padLeft(2, '0')).join()}';
}

/// Lenient number parsing: the AI sometimes sends numbers as text.
double _toDouble(dynamic v) =>
    v is num ? v.toDouble() : (v is String ? double.tryParse(v.trim()) ?? 0 : 0);

/// A record that can be merged between devices.
abstract class Syncable {
  String get id;
  int get updatedAt;
  bool get deleted;
  Map<String, dynamic> toJson();
}

// ---------------------------------------------------------------------------
// Classes and students
// ---------------------------------------------------------------------------

/// A class of students.
class ClassGroup implements Syncable {
  @override
  final String id;
  String name; // e.g. "Grade 8"
  String section; // e.g. "A", may be empty
  @override
  int updatedAt;
  @override
  bool deleted;

  ClassGroup({
    String? id,
    required this.name,
    this.section = '',
    int? updatedAt,
    this.deleted = false,
  })  : id = id ?? newId(),
        updatedAt = updatedAt ?? nowMs();

  /// Name for headings, e.g. "Grade 8 – A".
  String get label => section.isEmpty ? name : '$name – $section';

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'section': section,
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory ClassGroup.fromJson(Map<String, dynamic> j) => ClassGroup(
        id: j['id'],
        name: j['name'] ?? '',
        section: j['section'] ?? '',
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

/// A student of one class.
class Student implements Syncable {
  @override
  final String id;
  String classId;
  String name;
  String rollNo;
  @override
  int updatedAt;
  @override
  bool deleted;

  Student({
    String? id,
    required this.classId,
    required this.name,
    this.rollNo = '',
    int? updatedAt,
    this.deleted = false,
  })  : id = id ?? newId(),
        updatedAt = updatedAt ?? nowMs();

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'classId': classId,
        'name': name,
        'rollNo': rollNo,
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory Student.fromJson(Map<String, dynamic> j) => Student(
        id: j['id'],
        classId: j['classId'] ?? '',
        name: j['name'] ?? '',
        rollNo: j['rollNo'] ?? '',
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

// ---------------------------------------------------------------------------
// Attendance: one record per class per day.
// ---------------------------------------------------------------------------

enum AttendanceStatus { present, absent, late, excused }

extension AttendanceStatusX on AttendanceStatus {
  /// One letter for registers and the Excel sheet.
  String get code => switch (this) {
        AttendanceStatus.present => 'P',
        AttendanceStatus.absent => 'A',
        AttendanceStatus.late => 'L',
        AttendanceStatus.excused => 'E',
      };
  String get label => switch (this) {
        AttendanceStatus.present => 'Present',
        AttendanceStatus.absent => 'Absent',
        AttendanceStatus.late => 'Late',
        AttendanceStatus.excused => 'Excused',
      };
  /// Late students were there, so they count as present.
  bool get countsAsPresent =>
      this == AttendanceStatus.present || this == AttendanceStatus.late;
}

/// The attendance register of one class for one day.
class AttendanceSession implements Syncable {
  @override
  final String id;
  String classId;
  String date; // yyyy-MM-dd
  Map<String, AttendanceStatus> marks; // studentId -> status
  @override
  int updatedAt;
  @override
  bool deleted;

  AttendanceSession({
    String? id,
    required this.classId,
    required this.date,
    Map<String, AttendanceStatus>? marks,
    int? updatedAt,
    this.deleted = false,
  })  : // Same id on every device, so two registers for one day are merged.
        id = id ?? '$classId@$date',
        marks = marks ?? {},
        updatedAt = updatedAt ?? nowMs();

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'classId': classId,
        'date': date,
        'marks': marks.map((k, v) => MapEntry(k, v.name)),
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory AttendanceSession.fromJson(Map<String, dynamic> j) =>
      AttendanceSession(
        id: j['id'],
        classId: j['classId'],
        date: j['date'],
        marks: (j['marks'] as Map? ?? {}).map((k, v) => MapEntry(
            k as String,
            AttendanceStatus.values.firstWhere((s) => s.name == v,
                orElse: () => AttendanceStatus.absent))),
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

// ---------------------------------------------------------------------------
// Exams, marking schemes and answer scripts
// ---------------------------------------------------------------------------

/// One question of a marking scheme (rubric).
class RubricQuestion {
  String number; // "1", "2(a)", "Q5"
  String question;
  double maxMarks;
  String modelAnswer;
  String markingCriteria; // how partial credit is given

  RubricQuestion({
    required this.number,
    this.question = '',
    required this.maxMarks,
    this.modelAnswer = '',
    this.markingCriteria = '',
  });

  Map<String, dynamic> toJson() => {
        'number': number,
        'question': question,
        'maxMarks': maxMarks,
        'modelAnswer': modelAnswer,
        'markingCriteria': markingCriteria,
      };

  factory RubricQuestion.fromJson(Map<String, dynamic> j) => RubricQuestion(
        number: '${j['number'] ?? ''}',
        question: j['question'] ?? '',
        maxMarks: _toDouble(j['maxMarks']),
        modelAnswer: j['modelAnswer'] ?? '',
        markingCriteria: j['markingCriteria'] ?? '',
      );
}

/// A test in one subject: its paper, answer key and marking scheme.
class Exam implements Syncable {
  @override
  final String id;
  String classId;
  String subject;
  String title; // e.g. "Mid-term 2026"
  String date;
  List<String> questionPaperFiles; // file names in the media store
  List<String> answerKeyFiles;
  String answerKeyText; // optional typed answer key / instructions
  List<RubricQuestion> rubric;
  String gradingInstructions; // strictness, spelling policy, etc.
  @override
  int updatedAt;
  @override
  bool deleted;

  Exam({
    String? id,
    required this.classId,
    required this.subject,
    required this.title,
    String? date,
    List<String>? questionPaperFiles,
    List<String>? answerKeyFiles,
    this.answerKeyText = '',
    List<RubricQuestion>? rubric,
    this.gradingInstructions = '',
    int? updatedAt,
    this.deleted = false,
  })  : id = id ?? newId(),
        date = date ?? DateTime.now().toIso8601String().substring(0, 10),
        questionPaperFiles = questionPaperFiles ?? [],
        answerKeyFiles = answerKeyFiles ?? [],
        rubric = rubric ?? [],
        updatedAt = updatedAt ?? nowMs();

  double get maxMarks => rubric.fold(0.0, (a, q) => a + q.maxMarks);

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'classId': classId,
        'subject': subject,
        'title': title,
        'date': date,
        'questionPaperFiles': questionPaperFiles,
        'answerKeyFiles': answerKeyFiles,
        'answerKeyText': answerKeyText,
        'rubric': rubric.map((q) => q.toJson()).toList(),
        'gradingInstructions': gradingInstructions,
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory Exam.fromJson(Map<String, dynamic> j) => Exam(
        id: j['id'],
        classId: j['classId'] ?? '',
        subject: j['subject'] ?? '',
        title: j['title'] ?? '',
        date: j['date'],
        questionPaperFiles: List<String>.from(j['questionPaperFiles'] ?? []),
        answerKeyFiles: List<String>.from(j['answerKeyFiles'] ?? []),
        answerKeyText: j['answerKeyText'] ?? '',
        rubric: (j['rubric'] as List? ?? [])
            .map((e) => RubricQuestion.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        gradingInstructions: j['gradingInstructions'] ?? '',
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

/// Marks awarded for one question, with the examiner's reasoning.
class QuestionGrade {
  String number;
  double awarded;
  double maxMarks;
  String reason; // why these marks were given
  String studentAnswerSummary;
  int page; // 1-based page index of the answer within the script, 0 if unknown
  double yPosition; // 0..1 vertical position of the answer on that page

  QuestionGrade({
    required this.number,
    required this.awarded,
    required this.maxMarks,
    this.reason = '',
    this.studentAnswerSummary = '',
    this.page = 0,
    this.yPosition = 0,
  });

  Map<String, dynamic> toJson() => {
        'number': number,
        'awarded': awarded,
        'maxMarks': maxMarks,
        'reason': reason,
        'studentAnswerSummary': studentAnswerSummary,
        'page': page,
        'yPosition': yPosition,
      };

  factory QuestionGrade.fromJson(Map<String, dynamic> j) => QuestionGrade(
        number: '${j['number'] ?? ''}',
        awarded: _toDouble(j['awarded']),
        maxMarks: _toDouble(j['maxMarks']),
        reason: j['reason'] ?? '',
        studentAnswerSummary: j['studentAnswerSummary'] ?? '',
        page: (j['page'] as num?)?.toInt() ?? 0,
        yPosition: _toDouble(j['yPosition']),
      );
}

/// Progress of an answer sheet. `needsReview` means that it has marks but the
/// teacher should look at it, for example because no student matched.
enum ScriptStatus { pending, grading, graded, needsReview, failed }

/// One student's answer sheet (one or more photographed pages) for an exam.
class AnswerScript implements Syncable {
  @override
  final String id;
  String examId;
  String? studentId; // matched to the roster; null until identified
  String detectedName; // name / roll number read from the sheet by the AI
  String detectedRoll;
  List<String> pageFiles;
  ScriptStatus status;
  List<QuestionGrade> grades;
  String overallFeedback;
  String error;
  bool teacherEdited;
  @override
  int updatedAt;
  @override
  bool deleted;

  AnswerScript({
    String? id,
    required this.examId,
    this.studentId,
    this.detectedName = '',
    this.detectedRoll = '',
    List<String>? pageFiles,
    this.status = ScriptStatus.pending,
    List<QuestionGrade>? grades,
    this.overallFeedback = '',
    this.error = '',
    this.teacherEdited = false,
    int? updatedAt,
    this.deleted = false,
  })  : id = id ?? newId(),
        pageFiles = pageFiles ?? [],
        grades = grades ?? [],
        updatedAt = updatedAt ?? nowMs();

  double get total => grades.fold(0.0, (a, g) => a + g.awarded);
  double get maxTotal => grades.fold(0.0, (a, g) => a + g.maxMarks);

  /// Whether the sheet has marks, even if the teacher should still review it.
  bool get isChecked => status == ScriptStatus.graded || status == ScriptStatus.needsReview;

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'examId': examId,
        'studentId': studentId,
        'detectedName': detectedName,
        'detectedRoll': detectedRoll,
        'pageFiles': pageFiles,
        'status': status.name,
        'grades': grades.map((g) => g.toJson()).toList(),
        'overallFeedback': overallFeedback,
        'error': error,
        'teacherEdited': teacherEdited,
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory AnswerScript.fromJson(Map<String, dynamic> j) => AnswerScript(
        id: j['id'],
        examId: j['examId'] ?? '',
        studentId: j['studentId'],
        detectedName: j['detectedName'] ?? '',
        detectedRoll: j['detectedRoll'] ?? '',
        pageFiles: List<String>.from(j['pageFiles'] ?? []),
        status: ScriptStatus.values.firstWhere((s) => s.name == j['status'],
            orElse: () => ScriptStatus.pending),
        grades: (j['grades'] as List? ?? [])
            .map((e) => QuestionGrade.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        overallFeedback: j['overallFeedback'] ?? '',
        error: j['error'] ?? '',
        teacherEdited: j['teacherEdited'] ?? false,
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

// ---------------------------------------------------------------------------
// Generated question papers
// ---------------------------------------------------------------------------

/// Letter of a multiple-choice option: 0 -> a, 1 -> b…
String optionLetter(int index) => String.fromCharCode('a'.codeUnitAt(0) + index);

/// One question of a generated paper, with its answer.
class PaperQuestion {
  String number;
  String text;
  List<String> options; // for MCQs
  double marks;
  String answer;
  String markingCriteria;

  PaperQuestion({
    required this.number,
    required this.text,
    List<String>? options,
    required this.marks,
    this.answer = '',
    this.markingCriteria = '',
  }) : options = options ?? [];

  Map<String, dynamic> toJson() => {
        'number': number,
        'text': text,
        'options': options,
        'marks': marks,
        'answer': answer,
        'markingCriteria': markingCriteria,
      };

  factory PaperQuestion.fromJson(Map<String, dynamic> j) => PaperQuestion(
        number: '${j['number'] ?? ''}',
        text: '${j['text'] ?? ''}',
        options: [for (final o in (j['options'] as List? ?? [])) '$o'],
        marks: _toDouble(j['marks']),
        answer: '${j['answer'] ?? ''}',
        markingCriteria: j['markingCriteria'] ?? '',
      );
}

/// A part of a question paper, e.g. "Section A".
class PaperSection {
  String title;
  String instructions;
  List<PaperQuestion> questions;

  PaperSection(
      {required this.title, this.instructions = '', List<PaperQuestion>? questions})
      : questions = questions ?? [];

  Map<String, dynamic> toJson() => {
        'title': title,
        'instructions': instructions,
        'questions': questions.map((q) => q.toJson()).toList(),
      };

  factory PaperSection.fromJson(Map<String, dynamic> j) => PaperSection(
        title: j['title'] ?? '',
        instructions: j['instructions'] ?? '',
        questions: (j['questions'] as List? ?? [])
            .map((e) => PaperQuestion.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

/// A question paper set with the app.
class QuestionPaper implements Syncable {
  @override
  final String id;
  String title;
  String subject;
  String gradeLevel;
  int durationMinutes;
  String generalInstructions;
  List<PaperSection> sections;
  @override
  int updatedAt;
  @override
  bool deleted;

  QuestionPaper({
    String? id,
    required this.title,
    required this.subject,
    this.gradeLevel = '',
    this.durationMinutes = 60,
    this.generalInstructions = '',
    List<PaperSection>? sections,
    int? updatedAt,
    this.deleted = false,
  })  : id = id ?? newId(),
        sections = sections ?? [],
        updatedAt = updatedAt ?? nowMs();

  double get totalMarks => sections.fold(
      0.0, (a, s) => a + s.questions.fold(0.0, (b, q) => b + q.marks));

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subject': subject,
        'gradeLevel': gradeLevel,
        'durationMinutes': durationMinutes,
        'generalInstructions': generalInstructions,
        'sections': sections.map((s) => s.toJson()).toList(),
        'updatedAt': updatedAt,
        'deleted': deleted,
      };

  factory QuestionPaper.fromJson(Map<String, dynamic> j) => QuestionPaper(
        id: j['id'],
        title: j['title'] ?? '',
        subject: j['subject'] ?? '',
        gradeLevel: j['gradeLevel'] ?? '',
        durationMinutes: (j['durationMinutes'] as num?)?.toInt() ?? 60,
        generalInstructions: j['generalInstructions'] ?? '',
        sections: (j['sections'] as List? ?? [])
            .map((e) => PaperSection.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        updatedAt: j['updatedAt'],
        deleted: j['deleted'] ?? false,
      );
}

// ---------------------------------------------------------------------------
// Whole database snapshot (what gets saved to disk and exchanged on sync)
// ---------------------------------------------------------------------------

/// All records by id, including deleted ones.
class Snapshot {
  final Map<String, ClassGroup> classes;
  final Map<String, Student> students;
  final Map<String, AttendanceSession> attendance;
  final Map<String, Exam> exams;
  final Map<String, AnswerScript> scripts;
  final Map<String, QuestionPaper> papers;

  Snapshot({
    Map<String, ClassGroup>? classes,
    Map<String, Student>? students,
    Map<String, AttendanceSession>? attendance,
    Map<String, Exam>? exams,
    Map<String, AnswerScript>? scripts,
    Map<String, QuestionPaper>? papers,
  })  : classes = classes ?? {},
        students = students ?? {},
        attendance = attendance ?? {},
        exams = exams ?? {},
        scripts = scripts ?? {},
        papers = papers ?? {};

  static Map<String, dynamic> _enc<T extends Syncable>(Map<String, T> m) =>
      {for (final e in m.values) e.id: e.toJson()};

  static Map<String, T> _dec<T>(dynamic raw, T Function(Map<String, dynamic>) f) {
    final out = <String, T>{};
    if (raw is Map) {
      raw.forEach((k, v) => out[k as String] = f(Map<String, dynamic>.from(v)));
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'version': 1,
        'classes': _enc(classes),
        'students': _enc(students),
        'attendance': _enc(attendance),
        'exams': _enc(exams),
        'scripts': _enc(scripts),
        'papers': _enc(papers),
      };

  factory Snapshot.fromJson(Map<String, dynamic> j) => Snapshot(
        classes: _dec(j['classes'], ClassGroup.fromJson),
        students: _dec(j['students'], Student.fromJson),
        attendance: _dec(j['attendance'], AttendanceSession.fromJson),
        exams: _dec(j['exams'], Exam.fromJson),
        scripts: _dec(j['scripts'], AnswerScript.fromJson),
        papers: _dec(j['papers'], QuestionPaper.fromJson),
      );

  String encode() => jsonEncode(toJson());
  static Snapshot decode(String s) =>
      Snapshot.fromJson(Map<String, dynamic>.from(jsonDecode(s)));

  /// Merges [other] into this snapshot (last-writer-wins per record).
  /// Returns the number of records that changed locally.
  int mergeFrom(Snapshot other) =>
      _merge(classes, other.classes) +
      _merge(students, other.students) +
      _merge(attendance, other.attendance) +
      _merge(exams, other.exams) +
      _merge(scripts, other.scripts) +
      _merge(papers, other.papers);

  static int _merge<T extends Syncable>(Map<String, T> mine, Map<String, T> theirs) {
    var changed = 0;
    theirs.forEach((id, record) {
      final local = mine[id];
      if (local == null || record.updatedAt > local.updatedAt) {
        mine[id] = record;
        changed++;
      }
    });
    return changed;
  }

  /// Records changed after [sinceMs] (used for small Bluetooth deltas).
  Snapshot changedSince(int sinceMs) {
    Map<String, T> f<T extends Syncable>(Map<String, T> m) =>
        {for (final e in m.values) if (e.updatedAt > sinceMs) e.id: e};
    return Snapshot(
      classes: f(classes),
      students: f(students),
      attendance: f(attendance),
      exams: f(exams),
      scripts: f(scripts),
      papers: f(papers),
    );
  }

  /// Media file names referenced by records in this snapshot.
  Set<String> referencedFiles() => {
        for (final e in exams.values) ...e.questionPaperFiles,
        for (final e in exams.values) ...e.answerKeyFiles,
        for (final s in scripts.values) ...s.pageFiles,
      };
}
