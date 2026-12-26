import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'attachment_name.dart';

const _marker = '.maxim-lock';
final _privateDirectory = RegExp(r'^maxim-private-[0-9a-f-]{36}$');

/// A single private file for a native player or the system export dialog.
/// Never give a decrypted path to chat history, the outbox or a shared cache.
class PrivateMedia {
  PrivateMedia._(this.file, this._lock);
  final File file;
  final RandomAccessFile _lock;

  static Future<PrivateMedia> create({
    required Directory cache,
    required String name,
    Uint8List? bytes,
    File? source,
  }) async {
    if ((source == null) == (bytes == null)) throw ArgumentError();
    final folder = Directory(
      p.join(cache.path, 'maxim-private-${const Uuid().v4()}'),
    );
    await folder.create();
    var safe = attachmentName(name);
    if (safe.toLowerCase() == _marker) safe = '_$safe';
    final file = File(p.join(folder.path, safe));
    final marker = File(p.join(folder.path, _marker));
    await marker.create(exclusive: true);
    final lock = await marker.open(mode: FileMode.write);
    final media = PrivateMedia._(file, lock);
    try {
      await lock.lock(FileLock.exclusive);
      if (source != null) {
        await source.copy(file.path);
      } else {
        await file.writeAsBytes(bytes!);
      }
      return media;
    } catch (_) {
      await media.dispose();
      rethrow;
    }
  }

  Future<void> dispose() async {
    try {
      // Leave the marker in place when e.g. Windows has not released the
      // decoder's file handle yet. Otherwise startup could miss this file.
      try {
        if (await file.exists()) await file.delete();
      } finally {
        await _lock.close();
      }
      await File(p.join(file.parent.path, _marker)).delete();
      await file.parent.delete();
    } on FileSystemException {
      // Startup retries when the platform still holds the file.
    }
  }
}

/// Called before playback can start. A second desktop process may be running.
Future<void> clearPrivateMediaCache({Directory? cache}) async {
  try {
    final root = cache ?? await getTemporaryDirectory();
    await for (final item in root.list(followLinks: false)) {
      if (item is! Directory ||
          !_privateDirectory.hasMatch(p.basename(item.path))) {
        continue;
      }
      try {
        final marker = File(p.join(item.path, _marker));
        if (await FileSystemEntity.type(marker.path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        final lock = await marker.open(mode: FileMode.append);
        try {
          await lock.lock(FileLock.exclusive);
          await for (final entry in item.list(followLinks: false)) {
            if (entry is File && entry.path != marker.path) {
              await entry.delete();
            }
          }
        } finally {
          await lock.close();
        }
        await marker.delete();
        await item.delete();
      } on FileSystemException {
        // Locked or no longer present.
      }
    }
  } catch (_) {
    // Temporary storage may be unavailable on startup.
  }
}
