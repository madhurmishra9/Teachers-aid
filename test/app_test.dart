// Tests that cover whole features: every screen on a phone and a computer,
// the sync server's answers, importing students, and setting papers.

import 'dart:convert';
import 'dart:io';

import 'package:excel/excel.dart' as xl;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:teachers_aid/main.dart';
import 'package:teachers_aid/models/models.dart';
import 'package:teachers_aid/services/excel_export.dart';
import 'package:teachers_aid/services/grading_service.dart';
import 'package:teachers_aid/services/paper_generator.dart';
import 'package:teachers_aid/services/store.dart';
import 'package:teachers_aid/services/sync/lan_sync.dart';
import 'package:teachers_aid/services/sync/sync_common.dart';
import 'package:teachers_aid/services/sync/sync_manager.dart';
import 'package:teachers_aid/ui/classes_screen.dart';
import 'package:teachers_aid/ui/exams_screen.dart';
import 'package:teachers_aid/ui/papers_screen.dart';
import 'package:teachers_aid/ui/reports_screen.dart';
import 'package:teachers_aid/ui/scan_screen.dart';
import 'package:teachers_aid/ui/script_screen.dart';
import 'package:teachers_aid/ui/settings_screen.dart';
import 'package:teachers_aid/ui/sync_screen.dart';

Future<AppStore> _emptyStore() async {
  final store = AppStore();
  await store.init(overrideRoot: await Directory.systemTemp.createTemp('ta_app_test'));
  return store;
}

/// One class with two students. Asha's sheet is checked, Ravi was absent, and
/// a third sheet could not be matched to a student.
Future<AppStore> _schoolStore() async {
  final store = await _emptyStore();
  final db = store.db;
  db.classes['c'] = ClassGroup(id: 'c', name: 'Grade 8', section: 'A');
  db.students['asha'] = Student(id: 'asha', classId: 'c', name: 'Asha Verma', rollNo: '1');
  db.students['ravi'] = Student(id: 'ravi', classId: 'c', name: 'Ravi Kumar', rollNo: '2');
  db.exams['e'] = Exam(id: 'e', classId: 'c', subject: 'Science', title: 'Mid-term', date: '2026-01-02', rubric: [
    RubricQuestion(number: '1', question: 'What is a force?', maxMarks: 2, modelAnswer: 'A push or a pull'),
    RubricQuestion(number: '2', question: 'State the second law.', maxMarks: 3),
  ]);
  db.scripts['s1'] = AnswerScript(
    id: 's1',
    examId: 'e',
    studentId: 'asha',
    status: ScriptStatus.graded,
    overallFeedback: 'Good work',
    grades: [
      QuestionGrade(number: '1', awarded: 2, maxMarks: 2, reason: 'Correct'),
      QuestionGrade(number: '2', awarded: 1.5, maxMarks: 3, reason: 'The formula is missing'),
    ],
  );
  db.scripts['s2'] = AnswerScript(
    id: 's2',
    examId: 'e',
    detectedName: 'R. Kumr',
    status: ScriptStatus.needsReview,
    error: 'Review: could not match this sheet to a student.',
    grades: [QuestionGrade(number: '1', awarded: 1, maxMarks: 2, reason: 'Half right')],
  );
  final register = AttendanceSession(classId: 'c', date: '2026-01-02', marks: {
    'asha': AttendanceStatus.late,
    'ravi': AttendanceStatus.absent,
  });
  db.attendance[register.id] = register;
  db.papers['p'] = QuestionPaper(id: 'p', title: 'Unit test', subject: 'Science', sections: [
    PaperSection(title: 'Section A', instructions: 'Choose one', questions: [
      PaperQuestion(number: '1', text: 'Unit of force?', options: ['joule', 'newton'], marks: 1, answer: '(b)'),
    ]),
  ]);
  return store;
}

Widget _app(AppStore store, Widget home) => MultiProvider(
      key: UniqueKey(),
      providers: [
        ChangeNotifierProvider.value(value: store),
        ChangeNotifierProvider(create: (_) => SyncManager(store)),
        ChangeNotifierProvider(create: (_) => BatchGrader(store)),
      ],
      child: MaterialApp(theme: ThemeData(fontFamily: 'Noto'), home: home),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The default test font is much wider than real fonts, so texts would not fit.
  setUpAll(() =>
      (FontLoader('Noto')..addFont(rootBundle.load('assets/fonts/NotoSans-Regular.ttf'))).load());

  group('screens fit without layout errors', () {
    const sizes = {
      'small phone': Size(360, 2400),
      'phone': Size(400, 2400),
      'tablet': Size(700, 1600),
      'computer': Size(1280, 1600),
    };
    final screens = <String, Widget Function()>{
      'main window': () => const HomeShell(),
      'class': () => const ClassDetailScreen(classId: 'c'),
      'exam': () => const ExamDetailScreen(examId: 'e'),
      'scanning': () => const ScanScreen(examId: 'e'),
      'checked sheet': () => const ScriptScreen(scriptId: 's1'),
      'unmatched sheet': () => const ScriptScreen(scriptId: 's2'),
      'paper': () => const PaperDetailScreen(paperId: 'p'),
      'reports': () => const ReportsScreen(),
      'devices': () => const SyncScreen(standalone: true),
      'settings': () => const SettingsScreen(standalone: true),
    };
    for (final MapEntry(key: device, value: size) in sizes.entries) {
      for (final MapEntry(key: name, value: build) in screens.entries) {
        testWidgets('$name on a $device', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final store = (await tester.runAsync(_schoolStore))!;
          // The settings screen looks different for every AI engine.
          for (final engine in name == 'settings' ? ['claude', 'openai', 'local'] : ['claude']) {
            store.settings.aiProvider = engine;
            await tester.pumpWidget(_app(store, build()));
            await tester.pump(const Duration(seconds: 1));
            expect(tester.takeException(), isNull, reason: 'AI engine: $engine');
          }
        });
      }
    }
  });

  testWidgets('the main window opens every section', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = (await tester.runAsync(_schoolStore))!;
    await tester.pumpWidget(_app(store, const HomeShell()));
    final sections = {
      'Classes': ClassesScreen,
      'Checking': ExamsScreen,
      'Papers': PapersScreen,
      'Reports': ReportsScreen,
      'Devices': SyncScreen,
      'Settings': SettingsScreen,
    };
    for (final MapEntry(key: label, value: screen) in sections.entries) {
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text(label)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(screen), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a pasted student list accepts several layouts', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = (await tester.runAsync(_schoolStore))!;
    await tester.pumpWidget(_app(store, const Scaffold(body: StudentsTab(classId: 'c'))));
    await tester.tap(find.textContaining('Paste'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'Name, Roll\n12, Zoya\nKabir; 13B\n\n  \nNoor\nMeena\t14\t8A');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pump(const Duration(seconds: 1));
    final added = {
      for (final s in store.studentsOf('c'))
        if (s.id != 'asha' && s.id != 'ravi') s.name: s.rollNo,
    };
    expect(added, {'Zoya': '12', 'Kabir': '13B', 'Noor': '', 'Meena': '14'});
    await tester.pump(const Duration(seconds: 5)); // let the message disappear
  });

  group('Excel summary', () {
    /// The first sheet as text, one list per row.
    List<List<String>> summary(AppStore store, {required bool subjectsAsRows}) {
      final bytes = ExcelExporter(store)
          .build(classId: 'c', exams: store.examsOf('c'), subjectsAsRows: subjectsAsRows);
      final sheet = xl.Excel.decodeBytes(bytes).tables['Marks Summary']!;
      return [for (final row in sheet.rows) [for (final cell in row) '${cell?.value ?? ''}']];
    }

    test('students in rows', () async {
      final rows = summary(await _schoolStore(), subjectsAsRows: false);
      expect(rows[2], ['Roll No', 'Student Name', 'Science (/5)', 'Total', 'Max', 'Percentage']);
      expect(rows[3], ['1', 'Asha Verma', '3.5', '3.5', '5', '70']);
      expect(rows[4], ['2', 'Ravi Kumar', 'AB', '0', '5', '0']);
    });

    test('subjects in rows', () async {
      final rows = summary(await _schoolStore(), subjectsAsRows: true);
      expect(rows[2], ['Subject', 'Max', '1 Asha Verma', '2 Ravi Kumar']);
      expect(rows[3], ['Science', '5', '3.5', 'AB']);
      expect(rows[4], ['Total', '5', '3.5', '0']);
      expect(rows[5], ['Percentage', '', '70', '0']);
    });
  });

  group('sync server', () {
    late AppStore store;
    late LanSync lan;

    setUp(() async {
      HttpOverrides.global = null; // use real sockets on localhost
      store = await _schoolStore();
      lan = LanSync(store, onPeer: (_) {}, onLog: (_) {}, onChanged: () {});
      await lan.start();
    });
    tearDown(() => lan.stop());

    /// Sends a request signed with [code].
    Future<http.Response> send(String method, String path, {String? code, List<int>? body}) async {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final request = http.Request(method, Uri.parse('http://127.0.0.1:${lan.port}$path'));
      request.headers.addAll({
        'x-ta-device': 'other',
        'x-ta-ts': '$ts',
        'x-ta-sig': signRequest(code ?? store.settings.syncCode, 'other', ts),
      });
      if (body != null) request.bodyBytes = body;
      return http.Response.fromStream(await request.send());
    }

    test('introduces itself to devices with the same code', () async {
      final res = await send('GET', '/hello');
      expect(res.statusCode, 200);
      expect(jsonDecode(res.body)['id'], store.deviceId);
    });

    test('refuses every request with another code', () async {
      for (final (method, path) in [('GET', '/hello'), ('POST', '/sync'), ('GET', '/media/a.jpg')]) {
        expect((await send(method, path, code: 'wrong')).statusCode, 403, reason: path);
      }
    });

    test('merges received data and answers with the merged result', () async {
      final theirs = Snapshot(students: {'new': Student(id: 'new', classId: 'c', name: 'Zoya')});
      final res = await send('POST', '/sync', body: packSnapshot(theirs));
      expect(res.statusCode, 200);
      expect(store.studentById('new')?.name, 'Zoya');
      expect(unpackSnapshot(res.bodyBytes).students.keys, containsAll(['asha', 'ravi', 'new']));
    });

    test('damaged data changes nothing', () async {
      expect((await send('POST', '/sync', body: [1, 2, 3])).statusCode, 500);
      expect(store.studentsOf('c'), hasLength(2));
    });

    test('serves only files from the media folder', () async {
      final name = await store.addMedia(Uint8List.fromList([1, 2, 3]), 'jpg');
      expect((await send('GET', '/media/$name')).bodyBytes, [1, 2, 3]);
      expect((await send('GET', '/media/missing.jpg')).statusCode, 404);
      expect((await send('GET', '/media/..%2Fsettings.json')).statusCode, 404);
      expect((await send('GET', '/unknown')).statusCode, 404);
      expect((await send('POST', '/hello')).statusCode, 404);
    });
  });

  group('setting a paper', () {
    test('sends the choices and syllabus pages, and reads the paper', () async {
      HttpOverrides.global = null;
      final store = await _emptyStore();
      final page = await store.addMedia(Uint8List.fromList([1, 2, 3]), 'png');

      // A stand-in for a local OpenAI-compatible AI server.
      late Map<String, dynamic> request;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        request = jsonDecode(await utf8.decoder.bind(req).join());
        final paper = {
          'title': 'Forces test',
          'duration_minutes': '40',
          'sections': [
            {
              'title': 'A',
              'questions': [
                {
                  'number': 1,
                  'text': 'Unit of force?',
                  'options': ['joule', 'newton'],
                  'marks': '2',
                  'answer': '(b)',
                  'marking_criteria': 'All or nothing',
                },
              ],
            },
          ],
        };
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'choices': [
            {'finish_reason': 'stop', 'message': {'content': jsonEncode(paper)}},
          ],
        }));
        await req.response.close();
      });
      addTearDown(() => server.close(force: true));
      store.settings
        ..aiProvider = 'local'
        ..localKind = 'openai'
        ..localUrl = 'http://127.0.0.1:${server.port}'
        ..localModel = 'test-model';

      final paper = await PaperGenerator(store).generate(PaperRequest(
        subject: 'Physics',
        gradeLevel: '9',
        topics: 'Forces and motion',
        totalMarks: 25,
        syllabusFiles: ['not-on-this-device.png', page],
      ));

      final sent = jsonEncode(request);
      expect(sent, contains('Reference material'));
      expect(sent, contains('AQID')); // the page, base64-encoded
      expect(sent, contains('Forces and motion'));

      expect((paper.title, paper.subject, paper.gradeLevel), ('Forces test', 'Physics', '9'));
      expect((paper.durationMinutes, paper.totalMarks), (40, 2));
      final question = paper.sections.single.questions.single;
      expect(question.markingCriteria, 'All or nothing');

      final exam = PaperGenerator.toExam(paper, 'c');
      expect(exam.rubric.single.question, 'Unit of force?\nOptions: (a) joule  (b) newton');
      expect(exam.maxMarks, 2);
    });
  });
}
