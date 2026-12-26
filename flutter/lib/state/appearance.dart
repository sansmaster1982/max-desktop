import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Оформление относится к устройству и сохраняется при смене профиля.
final themeModeProvider = NotifierProvider<Appearance, ThemeMode>(
  Appearance.new,
);

class Appearance extends Notifier<ThemeMode> {
  static const _key = 'maxim_theme_mode_v1';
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
  ThemeMode build() {
    ref.onDispose(() => _disposed = true);
    unawaited(_restore());
    return ThemeMode.system;
  }

  Future<void> _restore() async {
    try {
      final saved = await _storage.read(key: _key);
      if (_disposed || _changed) return;
      state = switch (saved) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => ThemeMode.system,
      };
    } catch (_) {
      // Если хранилище пока недоступно, следуем оформлению устройства.
    }
  }

  /// Применяем сразу. При быстром переключении записи идут по очереди.
  Future<bool> setMode(ThemeMode mode) {
    _changed = true;
    state = mode;
    return _writes = _writes.then((_) async {
      try {
        await _storage.write(key: _key, value: mode.name);
        return true;
      } catch (_) {
        return false;
      }
    });
  }
}
