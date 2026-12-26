import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A device preference shared by Settings and every Windows Save As dialog.
/// If a removable drive is missing keep its preference for the next session.
class WindowsDownloads {
  const WindowsDownloads._(this.preferredPath, this.folder);

  static const _key = 'maxim_windows_download_folder_v1';
  static const _storage = FlutterSecureStorage();

  final String? preferredPath;
  final Directory? folder;

  bool get usingFallback =>
      preferredPath != null && preferredPath != folder?.path;

  static Future<WindowsDownloads> read({
    Future<Directory?> Function() defaultFolder = getDownloadsDirectory,
  }) async {
    String? preferred;
    try {
      preferred = await _storage.read(key: _key);
      if (preferred != null && p.isAbsolute(preferred)) {
        final directory = Directory(preferred);
        if (await directory.exists()) {
          return WindowsDownloads._(preferred, directory);
        }
      }
    } catch (_) {
      // The OS or the selected drive may be unavailable.
    }
    try {
      final directory = await defaultFolder();
      if (directory != null && await directory.exists()) {
        return WindowsDownloads._(preferred, directory);
      }
    } catch (_) {
      // Leave the initial folder to the system dialog as a last resort.
    }
    return WindowsDownloads._(preferred, null);
  }

  static Future<void> setPreferred(String? path) async {
    if (path == null) {
      await _storage.delete(key: _key);
      return;
    }
    if (!p.isAbsolute(path) || !await Directory(path).exists()) {
      throw const FileSystemException('Folder unavailable');
    }
    await _storage.write(key: _key, value: path);
  }
}
