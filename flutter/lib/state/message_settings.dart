import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

final sendOnEnterProvider = NotifierProvider<MessageSetting, bool>(
  () => MessageSetting(
    'maxim_send_on_enter_v1',
    defaultValue: defaultTargetPlatform == TargetPlatform.windows,
  ),
);

final showTypingProvider = NotifierProvider<MessageSetting, bool>(
  () => MessageSetting('maxim_show_typing_v1', defaultValue: true),
);

/// Each device preference restores and saves independently of the account.
class MessageSetting extends Notifier<bool> {
  MessageSetting(this._key, {required this.defaultValue});

  final String _key;
  final bool defaultValue;
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  bool _disposed = false;
  bool _changed = false;
  Future<bool> _writes = Future.value(true);

  @override
  bool build() {
    ref.onDispose(() => _disposed = true);
    unawaited(_restore());
    // Do not emit typing events until the saved preference is known.
    return false;
  }

  Future<void> _restore() async {
    try {
      final saved = await _storage.read(key: _key);
      if (_disposed || _changed) return;
      state = saved == null ? defaultValue : saved == 'true';
    } catch (_) {
      // Keep both features off if storage is locked.
    }
  }

  Future<bool> setEnabled(bool value) {
    _changed = true;
    state = value;
    return _writes = _writes.then((_) async {
      try {
        await _storage.write(key: _key, value: value.toString());
        return true;
      } catch (_) {
        return false;
      }
    });
  }
}
