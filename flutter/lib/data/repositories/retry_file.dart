import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// The original selection is missing, changed or cannot be verified.
class RetryFileMissing implements Exception {
  const RetryFileMissing();
}

/// Could not stage a private copy, for example when the cache is full.
class RetryFileCacheError implements Exception {
  const RetryFileCacheError();
}

Future<FileStat> _inspect(File file, int size) async {
  final path = file.path;
  if (size <= 0 ||
      path.isEmpty ||
      path.contains('\x00') ||
      p.split(path).contains('..') ||
      await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
    throw const RetryFileMissing();
  }
  // Check picker subdirectories and external selections. The trusted system
  // cache root can itself include platform aliases (e.g. /var on iOS).
  final root = Directory.systemTemp.absolute.path;
  var parent = file.absolute.parent;
  while (!p.equals(parent.path, root) &&
      !p.isWithin(parent.path, root) &&
      parent.path != parent.parent.path) {
    if (await FileSystemEntity.isLink(parent.path)) {
      // Foundation may return /var/.../Library/Caches while Dart's trusted
      // temp path starts at /private/var. Accept only this system alias, never
      // a link inside the app's cache or the user's chosen directory.
      if (Platform.isIOS &&
          parent.path == '/var' &&
          p.isWithin('/private/var', root) &&
          await parent.resolveSymbolicLinks() == '/private/var') {
        break;
      }
      throw const RetryFileMissing();
    }
    parent = parent.parent;
  }
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size != size) {
    throw const RetryFileMissing();
  }
  return stat;
}

/// Read at most the selection's original length, even if the source grows.
Stream<List<int>> _readSelection(File file, int size) async* {
  try {
    final before = await _inspect(file, size);
    var count = 0;
    await for (final chunk in file.openRead(0, size)) {
      count += chunk.length;
      yield chunk;
    }
    final after = await _inspect(file, size);
    if (count != size ||
        before.modified != after.modified ||
        before.changed != after.changed) {
      throw const RetryFileMissing();
    }
  } on FileSystemException {
    throw const RetryFileMissing();
  }
}

/// A failed fingerprint disables retry. Never infer identity from size alone.
Future<String?> retryFileDigest(String path, int? size) async {
  if (size == null || size <= 0) return null;
  return Isolate.run(() async {
    try {
      final bytes = _readSelection(File(path), size);
      return (await sha256.bind(bytes).single).toString();
    } on RetryFileMissing {
      return null;
    }
  });
}

/// The callback receives only the exact bytes that passed verification.
/// Reopening the selection after verification would race a picker overwrite.
Future<T> withVerifiedRetryFile<T>(
  String path,
  int size,
  String expectedDigest,
  Future<T> Function(File copy) upload,
) async {
  if (size <= 0 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedDigest)) {
    throw const RetryFileMissing();
  }
  Directory? staging;
  try {
    final File copy;
    try {
      staging = await Directory.systemTemp.createTemp('maxim-retry-');
      copy = File(p.join(staging.path, 'payload'));
      await copy.create(exclusive: true);
      final output = await copy.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in _readSelection(File(path), size)) {
          await output.writeFrom(chunk);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      final actual = await retryFileDigest(copy.path, size);
      if (actual == null) throw const RetryFileCacheError();
      if (actual != expectedDigest) throw const RetryFileMissing();
    } on FileSystemException {
      throw const RetryFileCacheError();
    }
    return await upload(copy);
  } finally {
    try {
      await staging?.delete(recursive: true);
    } on FileSystemException {
      // An evicted cache must not mask the upload result or cause a duplicate.
    }
  }
}
