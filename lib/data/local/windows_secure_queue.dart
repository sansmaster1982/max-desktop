import 'dart:async';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';

/// The Windows plugin reads and replaces one DPAPI-protected map for all keys.
/// Even reads can migrate legacy entries. Queue every operation on the shared
/// plugin so independent settings, accounts and chats cannot overwrite a save.
void installWindowsSecureQueue() {
  final current = FlutterSecureStoragePlatform.instance;
  if (current is _WindowsSecureQueue) return;
  FlutterSecureStoragePlatform.instance = _WindowsSecureQueue(current);
}

class _WindowsSecureQueue extends FlutterSecureStoragePlatform {
  _WindowsSecureQueue(this._storage);

  final FlutterSecureStoragePlatform _storage;
  Future<void> _tail = Future<void>.value();

  Future<T> _run<T>(Future<T> Function() operation) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      return await operation();
    } finally {
      // Only completion is shared. Results and errors belong to each caller.
      done.complete();
    }
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _run(() => _storage.write(key: key, value: value, options: options));

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) => _run(() => _storage.read(key: key, options: options));

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) => _run(() => _storage.containsKey(key: key, options: options));

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => _run(() => _storage.delete(key: key, options: options));

  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) =>
      _run(() => _storage.readAll(options: options));

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _run(() => _storage.deleteAll(options: options));
}
