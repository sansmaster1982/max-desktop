import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import '../../core/attachment_name.dart';
import '../../state/windows_downloads.dart';

Future<String?> _choosePath(String name) async {
  if (!Platform.isWindows) return FilePicker.platform.saveFile(fileName: name);
  final downloads = await WindowsDownloads.read();
  return FilePicker.platform.saveFile(
    fileName: name,
    initialDirectory: downloads.folder?.path,
    lockParentWindow: true,
  );
}

/// The Windows dialog returns only a path and confirms overwrites. Stage the
/// copy next to the destination so cancellation never truncates an old file.
Future<bool> saveWindowsAttachment({
  required String? name,
  required bool Function() current,
  File? source,
  Uint8List? bytes,
  Future<String?> Function(String) choose = _choosePath,
}) async {
  if ((source == null) == (bytes == null)) throw ArgumentError();
  if (!current()) return false;
  final path = await choose(attachmentName(name));
  if (path == null || !current()) return false;
  if (!p.isAbsolute(path) || p.basename(path).contains(':')) {
    throw const FormatException();
  }
  if (source != null && p.equals(source.path, path)) return true;
  final work = await Directory(p.dirname(path)).createTemp('.maxim-save-');
  final partial = File(p.join(work.path, 'copy.tmp'));
  try {
    if (!current()) return false;
    if (source != null) {
      await source.copy(partial.path);
    } else {
      await partial.writeAsBytes(bytes!, flush: true);
    }
    if (!current()) return false;
    await partial.rename(path);
    return true;
  } finally {
    if (await partial.exists()) await partial.delete();
    await work.delete();
  }
}
