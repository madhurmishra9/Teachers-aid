// AI question paper setting.

import '../models/models.dart';
import 'ai_engine.dart';
import 'store.dart';

/// The teacher's choices for a new question paper.
class PaperRequest {
  String subject;
  String gradeLevel;
  String topics; // syllabus / chapters to cover
  int totalMarks;
  int durationMinutes;
  int mcqCount;
  int shortCount;
  int longCount;
  String difficulty; // easy | medium | hard | mixed
  String language;
  String extraInstructions;
  List<String> syllabusFiles; // optional reference material (media file names)

  PaperRequest({
    this.subject = '',
    this.gradeLevel = '',
    this.topics = '',
    this.totalMarks = 50,
    this.durationMinutes = 90,
    this.mcqCount = 10,
    this.shortCount = 5,
    this.longCount = 3,
    this.difficulty = 'mixed',
    this.language = 'English',
    this.extraInstructions = '',
    List<String>? syllabusFiles,
  }) : syllabusFiles = syllabusFiles ?? [];
}

const _paperSchema = {
  'type': 'object',
  'properties': {
    'title': {'type': 'string'},
    'general_instructions': {'type': 'string'},
    'duration_minutes': {'type': 'integer'},
    'sections': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'title': {'type': 'string'},
          'instructions': {'type': 'string'},
          'questions': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'number': {'type': 'string'},
                'text': {'type': 'string'},
                'options': {
                  'type': 'array',
                  'items': {'type': 'string'}
                },
                'marks': {'type': 'number'},
                'answer': {'type': 'string'},
                'marking_criteria': {'type': 'string'},
              },
              'required': [
                'number',
                'text',
                'options',
                'marks',
                'answer',
                'marking_criteria'
              ],
              'additionalProperties': false,
            },
          },
        },
        'required': ['title', 'instructions', 'questions'],
        'additionalProperties': false,
      },
    },
  },
  'required': ['title', 'general_instructions', 'duration_minutes', 'sections'],
  'additionalProperties': false,
};

/// Sets question papers with the AI.
class PaperGenerator {
  final AppStore store;
  PaperGenerator(this.store);

  /// Asks the AI for a complete paper with answers and marking criteria.
  Future<QuestionPaper> generate(PaperRequest r) async {
    final client = createAiClient(store.settings);
    try {
      final syllabus = await _syllabusPages(r.syllabusFiles, client);
      final res = await client.structured(
        system: [
          ContentPart.text(
              'You are an expert teacher and paper setter who writes clear, '
              'unambiguous, syllabus-aligned exam papers with accurate answer '
              'keys.'),
        ],
        user: [
          if (syllabus.isNotEmpty) ContentPart.text('Reference material / syllabus pages:'),
          ...syllabus,
          ContentPart.text(_instructions(r)),
        ],
        schema: _paperSchema,
        maxTokens: 32000,
      );
      return QuestionPaper(
        title: '${res['title'] ?? '${r.subject} test'}',
        subject: r.subject,
        gradeLevel: r.gradeLevel,
        durationMinutes: asDouble(res['duration_minutes'], r.durationMinutes.toDouble()).toInt(),
        generalInstructions: '${res['general_instructions'] ?? ''}',
        sections: [
          for (final s in (res['sections'] as List? ?? []).whereType<Map>()) _section(s),
        ],
      );
    } finally {
      client.close();
    }
  }

  /// Loads the attached syllabus pages, skipping files not on this device.
  Future<List<ContentPart>> _syllabusPages(List<String> files, AiClient client) async {
    final pages = <ContentPart>[];
    for (final name in files) {
      final file = store.mediaFile(name);
      if (!await file.exists()) continue;
      if (!client.supportsPdf && mediaTypeFor(name) == 'application/pdf') {
        throw AiException('The local model cannot read PDF files. Attach photos of the '
            'syllabus pages instead, or switch to the online model.');
      }
      pages.add(await preparePart(await file.readAsBytes(), name));
    }
    return pages;
  }

  /// The teacher's choices as instructions for the model.
  static String _instructions(PaperRequest r) => '''
Set a question paper.
Subject: ${r.subject}
Class / grade: ${r.gradeLevel}
Topics / chapters to cover: ${r.topics.isEmpty ? 'the standard syllabus for this class' : r.topics}
Total marks: ${r.totalMarks} (the marks of all questions must add up to exactly this)
Duration: ${r.durationMinutes} minutes
Multiple-choice questions: ${r.mcqCount}
Short-answer questions: ${r.shortCount}
Long-answer questions: ${r.longCount}
Difficulty: ${r.difficulty}
Language of the paper: ${r.language}
${r.extraInstructions.isEmpty ? '' : 'Teacher\'s instructions: ${r.extraInstructions}'}

Group questions into sections (e.g. Section A – MCQ, Section B – Short answers,
Section C – Long answers). Number questions continuously across sections.
For MCQs put exactly four choices in "options" (without letter prefixes) and
the correct choice in "answer"; leave "options" empty for other questions.
For every question give a complete model answer and marking criteria that
explain how part marks are awarded. Cover the topics evenly and test a range
of skills (recall, understanding, application, analysis).''';

  static PaperSection _section(Map s) => PaperSection.fromJson({
        'title': '${s['title'] ?? ''}',
        'instructions': '${s['instructions'] ?? ''}',
        'questions': [
          for (final q in (s['questions'] as List? ?? []).whereType<Map>())
            // The model answers in snake_case, the app stores camelCase.
            {...Map<String, dynamic>.from(q), 'markingCriteria': q['marking_criteria']},
        ],
      });

  /// Converts a generated paper into an exam whose marking scheme is already
  /// filled in, so answer sheets can be checked straight away.
  static Exam toExam(QuestionPaper p, String classId) => Exam(
        classId: classId,
        subject: p.subject,
        title: p.title,
        rubric: [
          for (final s in p.sections)
            for (final q in s.questions)
              RubricQuestion(
                number: q.number,
                question: _questionText(q),
                maxMarks: q.marks,
                modelAnswer: q.answer,
                markingCriteria: q.markingCriteria,
              ),
        ],
      );

  /// Question text, followed by the choices of a multiple-choice question.
  static String _questionText(PaperQuestion q) {
    if (q.options.isEmpty) return q.text;
    final options = [for (final (i, option) in q.options.indexed) '(${optionLetter(i)}) $option'];
    return '${q.text}\nOptions: ${options.join('  ')}';
  }
}
