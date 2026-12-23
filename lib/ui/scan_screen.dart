// Adding answer sheets: photograph them one after another with the camera,
// or import hundreds of scans / photos at once.

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/store.dart';
import 'common.dart';

/// Adds answer sheets to an exam.
class ScanScreen extends StatefulWidget {
  final String examId;
  const ScanScreen({super.key, required this.examId});
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  int pagesPerStudent = 1;
  final List<String> current = []; // pages of the sheet being captured
  int addedThisSession = 0;
  bool busy = false;

  /// Stores [pages] as the answer sheet of one student.
  void _saveSheet(AppStore store, List<String> pages) {
    if (pages.isEmpty) return;
    store.upsertScript(AnswerScript(examId: widget.examId, pageFiles: List.of(pages)));
    addedThisSession++;
  }

  /// Saves the photos taken so far, even if pages are missing.
  void _finishCurrent(AppStore store) {
    _saveSheet(store, current);
    current.clear();
  }

  /// Camera loop: keeps reopening the camera until the teacher cancels it.
  Future<void> _cameraLoop(AppStore store) async {
    while (mounted) {
      final name = await capturePhoto(store);
      if (name == null) break;
      setState(() {
        current.add(name);
        if (current.length >= pagesPerStudent) _finishCurrent(store);
      });
    }
  }

  /// Imports many files at once and splits them into sheets, in order.
  Future<void> _import(AppStore store) async {
    setState(() => busy = true);
    try {
      final files = await pickMediaFiles(store);
      if (files.isEmpty) return;
      var sheets = 0;
      for (var i = 0; i < files.length; i += pagesPerStudent) {
        final end = (i + pagesPerStudent).clamp(0, files.length);
        _saveSheet(store, files.sublist(i, end));
        sheets++;
      }
      if (mounted) showSnack(context, 'Added $sheets answer sheet(s) from ${files.length} file(s)');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final exam = store.examById(widget.examId);
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Add sheets · ${exam?.subject ?? ''}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Pages per student', style: t.textTheme.titleSmall),
          const SizedBox(height: 8),
          _pagesPerStudentPicker(t),
          const SizedBox(height: 24),
          if (cameraAvailable) ...[
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(64)),
              onPressed: () => _cameraLoop(store),
              icon: const Icon(Icons.photo_camera, size: 28),
              label: const Text('Photograph sheets one by one'),
            ),
            const SizedBox(height: 6),
            Text('The camera reopens after every photo. Close the camera when you are done. '
                'Keep each page flat, well lit and fully in the frame.',
                style: t.textTheme.bodySmall),
            const SizedBox(height: 16),
          ],
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: busy ? null : () => _import(store),
            icon: busy
                ? buttonSpinner
                : const Icon(Icons.photo_library),
            label: const Text('Import photos / scanned PDFs (select many at once)'),
          ),
          const SizedBox(height: 6),
          Text('Files are added in file-name order, so scanner output like scan_001, scan_002… '
              'stays in sequence.',
              style: t.textTheme.bodySmall),
          if (!cameraAvailable) ...[
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: const Icon(Icons.phone_android),
                title: const Text('Tip: use your phone as a scanner'),
                subtitle: const Text('Open this exam on your phone and photograph the sheets. They arrive here '
                    'automatically over Wi-Fi, and you can check them on this computer.'),
              ),
            ),
          ],
          const SizedBox(height: 24),
          if (current.isNotEmpty) ..._unfinishedSheet(store, t),
          const SizedBox(height: 16),
          Text('Added in this session: $addedThisSession sheet(s) · '
              'total for this exam: ${store.scriptsOf(widget.examId).length}',
              style: t.textTheme.titleSmall),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              _finishCurrent(store);
              Navigator.pop(context);
            },
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Widget _pagesPerStudentPicker(ThemeData t) => Row(children: [
        IconButton.outlined(
            onPressed: pagesPerStudent > 1 ? () => setState(() => pagesPerStudent--) : null,
            icon: const Icon(Icons.remove)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text('$pagesPerStudent', style: t.textTheme.headlineSmall),
        ),
        IconButton.outlined(
            onPressed: () => setState(() => pagesPerStudent++), icon: const Icon(Icons.add)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            pagesPerStudent == 1
                ? 'Every photo is a different student.'
                : 'Every $pagesPerStudent photos in a row make one student\'s sheet.',
            style: t.textTheme.bodySmall,
          ),
        ),
      ]);

  /// Pages of a sheet that is not complete yet.
  List<Widget> _unfinishedSheet(AppStore store, ThemeData t) => [
        Text('Current student: ${current.length} of $pagesPerStudent page(s)', style: t.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final p in current) MediaThumb(store: store, name: p, size: 64),
        ]),
        const SizedBox(height: 8),
        FilledButton.tonal(
          onPressed: () => setState(() => _finishCurrent(store)),
          child: const Text('Finish this student now'),
        ),
      ];
}
