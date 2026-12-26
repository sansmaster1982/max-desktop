import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'attachment_name.dart';

/// Each recipient gets a temporary copy, never a mutable chat/download path.
class OutgoingFiles {
  OutgoingFiles._(this._folder);
  final Directory _folder;
  static const _channel = MethodChannel('maxim/attachment_actions');
  static const maxCount = 32;
  static const _limit = 1024 * 1024 * 1024;
  static bool get supported => const {
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  }.contains(defaultTargetPlatform);

  final _files = <Map<String, String>>[];
  int _size = 0;
  bool _handedOff = false;

  static Future<bool> desktopFile(File original, {required bool reveal}) async {
    if (defaultTargetPlatform != TargetPlatform.windows) return false;
    final path = p.windows.normalize(original.path);
    if (!p.windows.isAbsolute(path) ||
        p.windows
            .split(path)
            .any((part) => part.startsWith('maxim-private-'))) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(
            reveal ? 'revealFile' : 'openFile',
            {'path': path},
          ) ==
          true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<OutgoingFiles> create() async {
    final cache = await getTemporaryDirectory();
    final root = Directory(p.join(cache.path, 'maxim-share'));
    await root.create(recursive: true);
    if (await FileSystemEntity.isLink(root.path)) {
      throw const FileSystemException();
    }
    final batch = Directory(p.join(root.path, const Uuid().v4()));
    await batch.create();
    return OutgoingFiles._(batch);
  }

  static Future<void> cleanExpired() async {
    try {
      final root = Directory(
        p.join((await getTemporaryDirectory()).path, 'maxim-share'),
      );
      if (!await root.exists() || await FileSystemEntity.isLink(root.path)) {
        return;
      }
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final entry in root.list(followLinks: false)) {
        if (entry is! Directory ||
            !RegExp(r'^[a-f0-9-]{36}$').hasMatch(p.basename(entry.path))) {
          continue;
        }
        if ((await entry.stat()).modified.isBefore(cutoff)) {
          await entry.delete(recursive: true);
        }
      }
    } on FileSystemException {
      // The native host may have already discarded a batch.
    } on MissingPluginException {
      // No file system host in widget tests.
    } on PlatformException {
      // A cache unavailable during startup must not prevent sign-in.
    }
  }

  Future<void> add(
    File original, {
    required String name,
    required String mimeType,
    required bool encrypted,
    required bool Function() current,
  }) async {
    void check() {
      if (!current() || _handedOff || _files.length >= maxCount) {
        throw const FileSystemException();
      }
    }

    check();
    final path = await original.resolveSymbolicLinks();
    if (p.split(path).any((part) => part.startsWith('maxim-private-')) ||
        await FileSystemEntity.isLink(original.path)) {
      throw const FileSystemException();
    }
    final input = File(path);
    final stat = await input.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        stat.size + _size > _limit) {
      throw const FileSystemException();
    }
    var safe = attachmentName(name);
    if (encrypted) {
      // The only allowed source for a protected message is the original
      // .darkm attachment. Never accept a player's temporary audio source.
      if (!path.toLowerCase().endsWith('.darkm') ||
          !safe.toLowerCase().endsWith('.darkm')) {
        throw const FormatException();
      }
      mimeType = 'application/octet-stream';
    } else if (safe.toLowerCase().endsWith('.darkm') ||
        path.toLowerCase().endsWith('.darkm')) {
      throw const FormatException();
    }
    if (utf8.encode(safe).length > 240) {
      final ext = p.extension(safe);
      safe = "attachment${utf8.encode(ext).length <= 32 ? ext : ''}";
    }
    final dir =
        await Directory(
          p.join(_folder.path, _files.length.toString()),
        ).create();
    final copy = File(p.join(dir.path, safe));
    check();
    final output = copy.openWrite();
    try {
      var length = 0;
      await output.addStream(
        input.openRead().map((chunk) {
          check();
          length += chunk.length;
          if (length > stat.size) throw const FileSystemException();
          return chunk;
        }),
      );
      if (length != stat.size) throw const FileSystemException();
      await output.flush();
    } finally {
      await output.close();
    }
    final end = await input.stat();
    if (end.modified != stat.modified || end.size != stat.size) {
      throw const FileSystemException();
    }
    check();
    _size += stat.size;
    _files.add({'name': safe, 'path': copy.path, 'mimeType': mimeType});
  }

  Future<bool> present(bool Function() current) async {
    if (_files.isEmpty || _handedOff || !current() || !supported) return false;
    _handedOff =
        await _channel.invokeMethod<bool>('shareFiles', {'files': _files}) ==
        true;
    if (_handedOff && Platform.isWindows) {
      Timer(const Duration(hours: 1), () => unawaited(_remove()));
    }
    return _handedOff;
  }

  Future<void> dispose() async {
    if (_handedOff) return;
    await _remove();
  }

  Future<void> _remove() async {
    try {
      await _folder.delete(recursive: true);
    } on FileSystemException {
      // Already evicted, or in use. Startup also prunes stale copies.
    }
  }
}
