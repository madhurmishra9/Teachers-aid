// AI question paper setting.

import '../models/models.dart';
import 'ai_engine.dart';
import 'store.dart';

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

class PaperGenerator {
  final AppStore store;
  PaperGenerator(this.store);

  Future<QuestionPaper> generate(PaperRequest r) async {
    final client = createAiClient(store.settings);
    try {
      final user = <ContentPart>[];
      for (final f in r.syllabusFiles) {
        final file = store.mediaFile(f);
        if (await file.exists()) {
          if (!client.supportsPdf && mediaTypeFor(f) == 'application/pdf') {
            throw AiException('The local model cannot read PDF files. Attach photos of the '
                'syllabus pages instead, or switch to the online model.');
          }
          user.add(await preparePart(await file.readAsBytes(), f));
        }
      }
      if (user.isNotEmpty) {
        user.insert(0, ContentPart.text('Reference material / syllabus pages:'));
      }
      user.add(ContentPart.text('''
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
of skills (recall, understanding, application, analysis).'''));

      final res = await client.structured(
        system: [
          ContentPart.text(
              'You are an expert teacher and paper setter who writes clear, '
              'unambiguous, syllabus-aligned exam papers with accurate answer '
              'keys.'),
        ],
        user: user,
        schema: _paperSchema,
        maxTokens: 32000,
      );
      final sections = (res['sections'] as List? ?? [])
          .whereType<Map>()
          .map((s) => PaperSection.fromJson({
                'title': '${s['title'] ?? ''}',
                'instructions': '${s['instructions'] ?? ''}',
                'questions': (s['questions'] as List? ?? [])
                    .whereType<Map>()
                    .map((q) => {
                          ...Map<String, dynamic>.from(q),
                          'markingCriteria': q['marking_criteria'],
                        })
                    .toList(),
              }))
          .toList();
      return QuestionPaper(
        title: '${res['title'] ?? '${r.subject} test'}',
        subject: r.subject,
        gradeLevel: r.gradeLevel,
        durationMinutes: asDouble(res['duration_minutes'], r.durationMinutes.toDouble()).toInt(),
        generalInstructions: '${res['general_instructions'] ?? ''}',
        sections: sections,
      );
    } finally {
      client.close();
    }
  }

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
                question: q.options.isEmpty
                    ? q.text
                    : '${q.text}\nOptions: ${q.options.asMap().entries.map((e) => '(${String.fromCharCode(97 + e.key)}) ${e.value}').join('  ')}',
                maxMarks: q.marks,
                modelAnswer: q.answer,
                markingCriteria: q.markingCriteria,
              ),
        ],
      );
}
