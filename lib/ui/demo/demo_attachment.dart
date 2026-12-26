import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../l10n/strings.dart';

class DemoAttachmentError implements Exception {
  DemoAttachmentError(this.message);
  final String message;
}

/// The practice profile owns the bytes after confirmation. There is no path,
/// URL, upload ID or transport attachment that a real chat can pick up.
class DemoAttachment {
  DemoAttachment.file(String name, this.bytes)
    : name = _safeName(name),
      voiceMs = null;

  DemoAttachment.voice(this.bytes, int milliseconds)
    : name = uiText('Голосовое сообщение'),
      voiceMs = milliseconds;

  static const maxBytes = 8 * 1024 * 1024;
  final String name;
  final Uint8List bytes;
  final int? voiceMs;
  bool get isVoice => voiceMs != null;
  late final bool isImage =
      !isVoice &&
      const {
        'image/png',
        'image/jpeg',
        'image/webp',
        'image/gif',
        'image/bmp',
      }.contains(lookupMimeType('', headerBytes: bytes));

  static String _safeName(String name) {
    final label =
        name
            .split(RegExp(r'[/\\]'))
            .last
            .replaceAll(
              RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
              '',
            )
            .trim();
    return label.isEmpty ? uiText('Файл') : label;
  }

  String? get textPreview {
    if (isVoice || isImage || bytes.length > 256 * 1024 || bytes.contains(0)) {
      return null;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }

  static void validateSize(int size) {
    if (size <= 0) throw DemoAttachmentError(uiText('Пустой файл'));
    if (size > maxBytes) {
      throw DemoAttachmentError(uiText('Выберите файл размером до 8 МБ.'));
    }
  }

  void dispose() => bytes.fillRange(0, bytes.length, 0);
}

Future<DemoAttachment?> pickDemoAttachment() async {
  final result = await FilePicker.platform.pickFiles(
    allowCompression: false,
    lockParentWindow: Platform.isWindows,
  );
  if (result == null || result.files.isEmpty) return null;
  final picked = result.files.single;
  final path = picked.path;
  if (path == null ||
      !p.isAbsolute(path) ||
      p.split(path).contains('..') ||
      (Platform.isWindows && !RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path))) {
    throw const FormatException();
  }
  final file = File(path);
  try {
    return await readDemoFile(file, picked.name, picked.size);
  } finally {
    // These are the import locations of file_picker 8.3.7. Never clear the
    // plugin's whole cache, or remove an original selected on desktop.
    try {
      if (Platform.isAndroid) {
        final cache = await getTemporaryDirectory();
        await removeDemoImport(file, cache, android: true);
      } else if (Platform.isIOS) {
        await removeDemoImport(file, Directory.systemTemp, android: false);
      }
    } catch (_) {
      // The platform cache may be unavailable or already reclaimed.
    }
  }
}

Future<DemoAttachment> readDemoFile(File file, String name, int size) async {
  DemoAttachment.validateSize(size);
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FormatException();
  }
  final before = await file.stat();
  if (before.size != size) throw const FormatException();
  // Bound the read even if the source file grows while it is being read.
  final bytes = Uint8List(size);
  try {
    var offset = 0;
    await for (final chunk in file.openRead(0, size)) {
      bytes.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    final after = await file.stat();
    if (offset != size ||
        after.size != size ||
        after.modified != before.modified) {
      throw DemoAttachmentError(uiText('Файл изменился. Выберите его снова.'));
    }
    return DemoAttachment.file(name, bytes);
  } catch (_) {
    bytes.fillRange(0, size, 0);
    rethrow;
  }
}

Future<void> removeDemoImport(
  File file,
  Directory cache, {
  required bool android,
}) async {
  final parent = file.parent;
  if (android && !RegExp(r'^\d{13}$').hasMatch(p.basename(parent.path))) return;
  final root = await cache.resolveSymbolicLinks();
  final expected =
      android ? p.join(root, 'file_picker', p.basename(parent.path)) : root;
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      !p.equals(expected, await parent.resolveSymbolicLinks())) {
    return;
  }
  await file.delete();
  if (android) await parent.delete(); // Only if empty.
}
