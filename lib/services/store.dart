// Local persistence and app-wide state.
//
// Everything lives in the app's documents folder:
//   teachers_aid/data.json      – the synced database (Snapshot)
//   teachers_aid/settings.json  – device-local settings (API key, sync code…)
//   teachers_aid/media/         – photos / PDFs of papers and answer sheets
//
// The API key and the other settings never leave the device; only the
// Snapshot and media files are exchanged when devices sync.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

class AppSettings {
  String apiKey;
  String model;
  String effort; // low | medium | high | xhigh | max
  int concurrency; // answer sheets graded in parallel
  String deviceName;
  String syncCode; // devices with the same code sync with each other
  bool autoSyncWifi;
  bool bluetoothSync;
  String schoolName;

  // AI engine: 'claude' (online), 'openai' (online, ChatGPT models) or
  // 'local' (a model on this PC / network).
  String aiProvider;
  String openaiApiKey;
  String openaiModel;
  String localKind; // 'ollama' | 'openai'
  String localUrl;
  String localModel;
  String localApiKey; // only for OpenAI-compatible servers that need one
  int localConcurrency;

  bool get useLocalAi => aiProvider == 'local';
  bool get useOpenAi => aiProvider == 'openai';

  AppSettings({
    this.apiKey = '',
    this.model = 'claude-opus-5-5',
    this.effort = 'high',
    this.concurrency = 4,
    this.deviceName = '',
    this.syncCode = '',
    this.autoSyncWifi = true,
    this.bluetoothSync = true,
    this.schoolName = '',
    this.aiProvider = 'claude',
    this.openaiApiKey = '',
    this.openaiModel = 'gpt-6.2-sol',
    this.localKind = 'ollama',
    this.localUrl = '',
    this.localModel = '',
    this.localApiKey = '',
    this.localConcurrency = 1,
  });

  Map<String, dynamic> toJson() => {
        'apiKey': apiKey,
        'model': model,
        'effort': effort,
        'concurrency': concurrency,
        'deviceName': deviceName,
        'syncCode': syncCode,
        'autoSyncWifi': autoSyncWifi,
        'bluetoothSync': bluetoothSync,
        'schoolName': schoolName,
        'aiProvider': aiProvider,
        'openaiApiKey': openaiApiKey,
        'openaiModel': openaiModel,
        'localKind': localKind,
        'localUrl': localUrl,
        'localModel': localModel,
        'localApiKey': localApiKey,
        'localConcurrency': localConcurrency,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        apiKey: j['apiKey'] ?? '',
        model: j['model'] ?? 'claude-opus-5-5',
        effort: j['effort'] ?? 'high',
        concurrency: (j['concurrency'] as num?)?.toInt() ?? 4,
        deviceName: j['deviceName'] ?? '',
        syncCode: j['syncCode'] ?? '',
        autoSyncWifi: j['autoSyncWifi'] ?? true,
        bluetoothSync: j['bluetoothSync'] ?? true,
        schoolName: j['schoolName'] ?? '',
        aiProvider: j['aiProvider'] ?? 'claude',
        openaiApiKey: j['openaiApiKey'] ?? '',
        openaiModel: j['openaiModel'] ?? 'gpt-6.2-sol',
        localKind: j['localKind'] ?? 'ollama',
        localUrl: j['localUrl'] ?? '',
        localModel: j['localModel'] ?? '',
        localApiKey: j['localApiKey'] ?? '',
        localConcurrency: (j['localConcurrency'] as num?)?.toInt() ?? 1,
      );
}

class AppStore extends ChangeNotifier {
  late Directory root;
  late Directory mediaDir;
  Snapshot db = Snapshot();
  AppSettings settings = AppSettings();
  Timer? _saveTimer;

  /// Stable id of this installation, used to tell devices apart during sync.
  String deviceId = '';

  Future<void> init({Directory? overrideRoot}) async {
    final base = overrideRoot ?? await _baseDir();
    root = Directory('${base.path}${Platform.pathSeparator}teachers_aid');
    mediaDir = Directory('${root.path}${Platform.pathSeparator}media');
    await mediaDir.create(recursive: true);

    final dataFile = _file('data.json');
    if (await dataFile.exists()) {
      try {
        db = Snapshot.decode(await dataFile.readAsString());
      } catch (e) {
        // Keep a copy of the unreadable file instead of silently losing it.
        await dataFile.copy('${dataFile.path}.corrupt-${nowMs()}');
      }
    }
    final settingsFile = _file('settings.json');
    if (await settingsFile.exists()) {
      try {
        final j = jsonDecode(await settingsFile.readAsString());
        settings = AppSettings.fromJson(Map<String, dynamic>.from(j));
        deviceId = j['deviceId'] ?? '';
      } catch (_) {}
    }
    if (deviceId.isEmpty) deviceId = newId();
    if (settings.deviceName.isEmpty) {
      settings.deviceName = _defaultDeviceName();
    }
    if (settings.syncCode.isEmpty) {
      settings.syncCode = (100000 + Random.secure().nextInt(900000)).toString();
    }
    await saveSettings();
  }

  /// Documents folder where available; some Linux desktops have no XDG
  /// documents directory, so fall back to the app support folder or home.
  static Future<Directory> _baseDir() async {
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {}
    try {
      return await getApplicationSupportDirectory();
    } catch (_) {}
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null) return Directory(home);
    return Directory.systemTemp;
  }

  String _defaultDeviceName() {
    try {
      final host = Platform.localHostname;
      if (host.isNotEmpty && host != 'localhost') return host;
    } catch (_) {}
    return '${Platform.operatingSystem[0].toUpperCase()}'
        '${Platform.operatingSystem.substring(1)} device';
  }

  File _file(String name) => File('${root.path}${Platform.pathSeparator}$name');

  File mediaFile(String name) =>
      File('${mediaDir.path}${Platform.pathSeparator}$name');

  Future<void> saveSettings() async {
    await _file('settings.json').writeAsString(
        jsonEncode({...settings.toJson(), 'deviceId': deviceId}));
    notifyListeners();
  }

  /// Marks the data as changed: notifies the UI and schedules a save.
  void changed() {
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), saveNow);
  }

  Future<void> saveNow() async {
    _saveTimer?.cancel();
    final f = _file('data.json');
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(db.encode());
    await tmp.rename(f.path);
  }

  /// Copies bytes into the media folder and returns the stored file name.
  Future<String> addMedia(Uint8List bytes, String extension) async {
    var ext = extension.toLowerCase().replaceAll('.', '');
    if (ext.isEmpty) ext = 'jpg';
    final name = '${newId()}.$ext';
    await mediaFile(name).writeAsBytes(bytes, flush: true);
    return name;
  }

  Future<bool> hasMedia(String name) => mediaFile(name).exists();

  // -------------------------------------------------------------------------
  // Convenience queries (tombstoned records are hidden)
  // -------------------------------------------------------------------------

  List<ClassGroup> get classes =>
      db.classes.values.where((c) => !c.deleted).toList()
        ..sort((a, b) => a.name.compareTo(b.name));

  ClassGroup? classById(String? id) {
    final c = db.classes[id];
    return (c == null || c.deleted) ? null : c;
  }

  List<Student> studentsOf(String classId) => db.students.values
      .where((s) => !s.deleted && s.classId == classId)
      .toList()
    ..sort(_studentOrder);

  static int _studentOrder(Student a, Student b) {
    final ra = int.tryParse(a.rollNo), rb = int.tryParse(b.rollNo);
    if (ra != null && rb != null && ra != rb) return ra.compareTo(rb);
    final c = a.rollNo.compareTo(b.rollNo);
    return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  Student? studentById(String? id) {
    final s = db.students[id];
    return (s == null || s.deleted) ? null : s;
  }

  List<Exam> examsOf(String? classId) => db.exams.values
      .where((e) => !e.deleted && (classId == null || e.classId == classId))
      .toList()
    ..sort((a, b) => b.date.compareTo(a.date));

  Exam? examById(String? id) {
    final e = db.exams[id];
    return (e == null || e.deleted) ? null : e;
  }

  List<AnswerScript> scriptsOf(String examId) => db.scripts.values
      .where((s) => !s.deleted && s.examId == examId)
      .toList()
    ..sort((a, b) => a.id.compareTo(b.id));

  List<QuestionPaper> get papers =>
      db.papers.values.where((p) => !p.deleted).toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  AttendanceSession? attendanceFor(String classId, String date) {
    final a = db.attendance['$classId@$date'];
    return (a == null || a.deleted) ? null : a;
  }

  List<AttendanceSession> attendanceOf(String classId) => db.attendance.values
      .where((a) => !a.deleted && a.classId == classId)
      .toList()
    ..sort((a, b) => a.date.compareTo(b.date));

  // -------------------------------------------------------------------------
  // Mutations – every write bumps updatedAt so sync picks the newest copy.
  // -------------------------------------------------------------------------

  void upsertClass(ClassGroup c) {
    c.updatedAt = nowMs();
    db.classes[c.id] = c;
    changed();
  }

  void deleteClass(ClassGroup c) {
    c
      ..deleted = true
      ..updatedAt = nowMs();
    for (final s in studentsOf(c.id)) {
      s
        ..deleted = true
        ..updatedAt = nowMs();
    }
    changed();
  }

  void upsertStudent(Student s) {
    s.updatedAt = nowMs();
    db.students[s.id] = s;
    changed();
  }

  void deleteStudent(Student s) {
    s
      ..deleted = true
      ..updatedAt = nowMs();
    changed();
  }

  void upsertAttendance(AttendanceSession a) {
    a.updatedAt = nowMs();
    db.attendance[a.id] = a;
    changed();
  }

  void upsertExam(Exam e) {
    e.updatedAt = nowMs();
    db.exams[e.id] = e;
    changed();
  }

  void deleteExam(Exam e) {
    e
      ..deleted = true
      ..updatedAt = nowMs();
    for (final s in scriptsOf(e.id)) {
      s
        ..deleted = true
        ..updatedAt = nowMs();
    }
    changed();
  }

  void upsertScript(AnswerScript s) {
    s.updatedAt = nowMs();
    db.scripts[s.id] = s;
    changed();
  }

  void deleteScript(AnswerScript s) {
    s
      ..deleted = true
      ..updatedAt = nowMs();
    changed();
  }

  void upsertPaper(QuestionPaper p) {
    p.updatedAt = nowMs();
    db.papers[p.id] = p;
    changed();
  }

  void deletePaper(QuestionPaper p) {
    p
      ..deleted = true
      ..updatedAt = nowMs();
    changed();
  }

  /// Merges a snapshot received from another device.
  int mergeRemote(Snapshot remote) {
    final n = db.mergeFrom(remote);
    if (n > 0) changed();
    return n;
  }
}
