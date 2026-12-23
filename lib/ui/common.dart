import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/store.dart';

/// Marks without needless decimals: 3 rather than 3.0, but 2.5.
String fmtMarks(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Today as yyyy-mm-dd, the date format used throughout the data.
String todayIso() => DateTime.now().toIso8601String().substring(0, 10);

bool get isMobile => Platform.isAndroid || Platform.isIOS;

/// Shows a short message at the bottom, replacing any earlier one.
void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Asks before something that cannot be undone. True if the user agreed.
Future<bool> confirm(BuildContext context, String title, String message,
    {String ok = 'Delete'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r ?? false;
}

/// Asks for one text. Null if the user cancelled.
Future<String?> promptText(BuildContext context, String title,
    {String initial = '', String hint = '', int maxLines = 1}) async {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        maxLines: maxLines,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('OK')),
      ],
    ),
  );
}

const pdfMimeType = 'application/pdf';
const excelMimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// Saves an exported file: share sheet on phones, save dialog on computers.
Future<void> saveOrShare(BuildContext context, Uint8List bytes, String fileName,
    {String mimeType = 'application/octet-stream'}) async {
  try {
    if (isMobile) {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}$fileName');
      await f.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(f.path, mimeType: mimeType)],
        title: fileName,
      ));
    } else {
      final uri = await FilePicker.saveFile(
          fileName: fileName, bytes: bytes, mimeType: mimeType, dialogTitle: 'Save $fileName');
      if (uri != null && context.mounted) showSnack(context, 'Saved $fileName');
    }
  } catch (e) {
    if (context.mounted) showSnack(context, 'Could not save: $e');
  }
}

/// Lets the teacher pick photos/PDFs from disk or the gallery. Returns the
/// names of the files copied into the app's media store, in order.
Future<List<String>> pickMediaFiles(AppStore store, {bool allowPdf = true}) async {
  final files = await FilePicker.pickFiles(
    dialogTitle: 'Choose photos or scans',
    type: allowPdf ? FileType.custom : FileType.image,
    allowedExtensions: allowPdf ? ['jpg', 'jpeg', 'png', 'webp', 'heic', 'pdf'] : null,
  );
  files.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  final out = <String>[];
  for (final f in files) {
    final bytes = await f.readAsBytes();
    out.add(await store.addMedia(bytes, f.extension ?? 'jpg'));
  }
  return out;
}

/// Takes one photo with the camera (phones/tablets). Returns the stored name.
Future<String?> capturePhoto(AppStore store) async {
  final x = await ImagePicker().pickImage(
    source: ImageSource.camera,
    maxWidth: 3000,
    maxHeight: 3000,
    imageQuality: 90,
  );
  if (x == null) return null;
  return store.addMedia(await x.readAsBytes(), 'jpg');
}

bool get cameraAvailable => isMobile;

/// The small busy indicator used inside buttons.
const buttonSpinner = SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));

/// Friendly placeholder for lists that have nothing in them yet.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  const EmptyState(
      {super.key, required this.icon, required this.title, required this.message, this.action});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 56, color: t.colorScheme.outline),
          const SizedBox(height: 12),
          Text(title, style: t.textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(message,
              style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
              textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
  }
}

/// Thumbnail of a stored photo (or a PDF icon).
class MediaThumb extends StatelessWidget {
  final AppStore store;
  final String name;
  final double size;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  const MediaThumb(
      {super.key, required this.store, required this.name, this.size = 84, this.onTap, this.onRemove});

  @override
  Widget build(BuildContext context) {
    final f = store.mediaFile(name);
    final scheme = Theme.of(context).colorScheme;
    Widget child;
    if (name.endsWith('.pdf')) {
      child = Icon(Icons.picture_as_pdf, size: size * 0.5, color: scheme.error);
    } else if (!f.existsSync()) {
      child = Tooltip(
          message: 'Not on this device yet – it will arrive with the next Wi-Fi sync',
          child: Icon(Icons.cloud_download_outlined, color: scheme.outline));
    } else {
      child = Image.file(f, fit: BoxFit.cover, width: size, height: size, cacheWidth: (size * 2).toInt());
    }
    return Stack(children: [
      InkWell(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: scheme.outlineVariant),
          ),
          alignment: Alignment.center,
          child: child,
        ),
      ),
      if (onRemove != null)
        Positioned(
          right: 0,
          top: 0,
          child: InkWell(
            onTap: onRemove,
            child: Container(
              decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle),
              child: Icon(Icons.close, size: 18, color: scheme.error),
            ),
          ),
        ),
    ]);
  }
}

/// Full-screen zoomable image viewer.
class ImageViewer extends StatelessWidget {
  final AppStore store;
  final List<String> files;
  final int initial;
  const ImageViewer({super.key, required this.store, required this.files, this.initial = 0});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${files.length} page(s)')),
      body: PageView.builder(
        controller: PageController(initialPage: initial),
        itemCount: files.length,
        itemBuilder: (_, i) {
          final f = store.mediaFile(files[i]);
          if (files[i].endsWith('.pdf') || !f.existsSync()) {
            return Center(child: Text(files[i].endsWith('.pdf') ? 'PDF document' : 'Not on this device yet'));
          }
          return InteractiveViewer(maxScale: 6, child: Center(child: Image.file(f)));
        },
      ),
    );
  }
}
