import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:excel/excel.dart' as xl;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:teachers_aid/models/models.dart';
import 'package:teachers_aid/services/claude_client.dart';
import 'package:teachers_aid/services/excel_export.dart';
import 'package:teachers_aid/services/grading_service.dart';
import 'package:teachers_aid/services/pdf_export.dart';
import 'package:teachers_aid/services/store.dart';
import 'package:teachers_aid/services/sync/lan_sync.dart';
import 'package:teachers_aid/services/sync/sync_common.dart';

Future<AppStore> _store() async {
  final dir = await Directory.systemTemp.createTemp('ta_test');
  final s = AppStore();
  await s.init(overrideRoot: dir);
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sync merge', () {
    test('newest edit wins, both directions', () {
      final a = Snapshot(), b = Snapshot();
      final s1 = Student(classId: 'c', name: 'Asha', updatedAt: 100);
      a.students[s1.id] = s1;
      final s1b = Student.fromJson({...s1.toJson(), 'name': 'Asha Verma', 'updatedAt': 200});
      b.students[s1.id] = s1b;
      final s2 = Student(classId: 'c', name: 'Rahul', updatedAt: 150);
      b.students[s2.id] = s2;

      expect(a.mergeFrom(b), 2);
      expect(a.students[s1.id]!.name, 'Asha Verma');
      expect(b.mergeFrom(a), 0);
    });

    test('snapshot survives gzip round trip and delta filter', () {
      final s = Snapshot();
      final e = Exam(classId: 'c', subject: 'Science', title: 'T1', updatedAt: 10, rubric: [
        RubricQuestion(number: '1', maxMarks: 5, modelAnswer: 'Photosynthesis'),
      ]);
      s.exams[e.id] = e;
      final back = unpackSnapshot(packSnapshot(s));
      expect(back.exams[e.id]!.rubric.single.modelAnswer, 'Photosynthesis');
      expect(s.changedSince(10).exams, isEmpty);
      expect(s.changedSince(9).exams, hasLength(1));
    });

    test('request signatures', () {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final sig = signRequest('123456', 'dev', ts);
      expect(verifySignature('123456', 'dev', ts, sig), isTrue);
      expect(verifySignature('654321', 'dev', ts, sig), isFalse);
      expect(verifySignature('123456', 'dev', ts - 3600 * 1000, signRequest('123456', 'dev', ts - 3600 * 1000)),
          isFalse);
      expect(isSafeMediaName('abc-123.jpg'), isTrue);
      expect(isSafeMediaName('../secret.json'), isFalse);
    });
  });

  test('grading parses, clamps and matches students', () async {
    final store = await _store();
    store.settings.apiKey = 'test-key';
    final cls = ClassGroup(name: '8');
    store.upsertClass(cls);
    final asha = Student(classId: cls.id, name: 'Asha Verma', rollNo: '1');
    final ravi = Student(classId: cls.id, name: 'Ravi Kumar', rollNo: '2');
    store.upsertStudent(asha);
    store.upsertStudent(ravi);
    final exam = Exam(classId: cls.id, subject: 'Science', title: 'T1', rubric: [
      RubricQuestion(number: '1', maxMarks: 2),
      RubricQuestion(number: '2(a)', maxMarks: 3),
    ]);
    store.upsertExam(exam);
    final page = await store.addMedia(Uint8List.fromList(List.filled(10, 1)), 'png');
    final script = AnswerScript(examId: exam.id, pageFiles: [page]);
    store.upsertScript(script);

    late Map<String, dynamic> sent;
    final mock = MockClient((req) async {
      sent = jsonDecode(req.body);
      final out = {
        'student_name': 'Ravi Kumaar',
        'roll_number': '',
        'matched_student_id': '',
        'questions': [
          {'number': 'Q1', 'awarded': 5, 'max_marks': 2, 'student_answer_summary': 'x', 'reason': 'ok', 'page': 1, 'y_position': 0.2},
          {'number': '2 (a)', 'awarded': 1.5, 'max_marks': 3, 'student_answer_summary': 'y', 'reason': 'partly', 'page': 1, 'y_position': 0.6},
        ],
        'overall_feedback': 'Good',
        'needs_review': false,
        'review_note': '',
      };
      return http.Response(
          jsonEncode({
            'stop_reason': 'end_turn',
            'content': [
              {'type': 'text', 'text': jsonEncode(out)}
            ],
          }),
          200);
    });
    final client = ClaudeClient(apiKey: 'k', model: 'claude-opus-5-5', effort: 'high', httpClient: mock);
    await GradingService(store).gradeScript(exam, script, client: client);

    expect(sent['model'], 'claude-opus-5-5');
    expect(sent['output_config']['format']['type'], 'json_schema');
    expect(sent['system'][0]['cache_control'], {'type': 'ephemeral'});
    expect(script.grades[0].awarded, 2); // clamped to max
    expect(script.grades[1].awarded, 1.5);
    expect(script.total, 3.5);
    expect(script.studentId, ravi.id); // fuzzy name match
    expect(script.status, ScriptStatus.graded);

    // Excel: students as rows, subjects as columns.
    final bytes = ExcelExporter(store).build(classId: cls.id, exams: [exam]);
    final book = xl.Excel.decodeBytes(bytes);
    final summary = book.tables['Marks Summary']!;
    final header = summary.rows[2].map((c) => c?.value.toString()).toList();
    expect(header, containsAll(['Roll No', 'Student Name', 'Science (/5)', 'Total']));
    final raviRow = summary.rows.firstWhere((r) => r[1]?.value.toString() == 'Ravi Kumar');
    expect(raviRow[2]?.value.toString(), '3.5');
    final ashaRow = summary.rows.firstWhere((r) => r[1]?.value.toString() == 'Asha Verma');
    expect(ashaRow[2]?.value.toString(), 'AB');
    expect(book.tables.keys, contains('Science Why'));

    // Marked PDF renders (page image is invalid, so only the summary page).
    final pdf = await PdfExporter(store).markedScript(exam, script);
    expect(pdf.length, greaterThan(500));
  });

  test('two devices sync data and photos over the network', () async {
    HttpOverrides.global = null; // use real sockets on localhost
    final a = await _store(), b = await _store();
    a.settings.syncCode = b.settings.syncCode = '424242';
    final cls = ClassGroup(name: 'Grade 5');
    a.upsertClass(cls);
    final photo = await a.addMedia(Uint8List.fromList(List.generate(2000, (i) => i % 256)), 'jpg');
    final exam = Exam(classId: cls.id, subject: 'English', title: 'T1');
    a.upsertExam(exam);
    a.upsertScript(AnswerScript(examId: exam.id, pageFiles: [photo]));
    b.upsertStudent(Student(classId: cls.id, name: 'Zoya', rollNo: '7'));

    final logs = <String>[];
    final lanA = LanSync(a, onPeer: (_) {}, onLog: logs.add, onChanged: () {});
    final lanB = LanSync(b, onPeer: (_) {}, onLog: logs.add, onChanged: () {});
    await lanA.start();
    await lanB.start();
    try {
      final peer = await lanB.hello('127.0.0.1', lanA.port!);
      expect(peer.id, a.deviceId);
      await lanB.syncWith(peer);
      // B now has A's class, exam, script and the photo; A got B's student.
      expect(b.classById(cls.id)?.name, 'Grade 5');
      expect(b.scriptsOf(exam.id), hasLength(1));
      expect(await b.mediaFile(photo).readAsBytes(), await a.mediaFile(photo).readAsBytes());
      expect(a.studentsOf(cls.id).single.name, 'Zoya');

      // A device with a different code is refused.
      b.settings.syncCode = '111111';
      expect(() => lanB.hello('127.0.0.1', lanA.port!), throwsA(isA<Exception>()));
    } finally {
      await lanA.stop();
      await lanB.stop();
    }
  });
}
