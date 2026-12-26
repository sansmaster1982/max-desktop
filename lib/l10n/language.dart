import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';

import 'strings.dart';

final appLanguage = LanguagePreference();
final appLocales = [
  for (final code in languageNames.keys)
    code == 'pt' ? const Locale('pt', 'BR') : Locale(code),
];

/// A device preference. It never changes the account, connection or protocol.
class LanguagePreference extends ValueNotifier<String?> {
  LanguagePreference() : super(null);

  static const _key = 'maxim_ui_language_v1';
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  Future<bool> _writes = Future.value(true);

  Future<void> restore() async {
    try {
      final code = await _storage.read(key: _key);
      value = languageNames.containsKey(code) ? code : null;
    } catch (_) {
      value = null;
    }
  }

  Future<bool> select(String? code) {
    if (code != null && !languageNames.containsKey(code)) {
      return Future.value(false);
    }
    value = code;
    return _writes = _writes.then((_) async {
      try {
        if (code == null) {
          await _storage.delete(key: _key);
        } else {
          await _storage.write(key: _key, value: code);
        }
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  Locale? get selected =>
      appLocales.where((l) => l.languageCode == value).firstOrNull;

  Locale resolve(List<Locale>? preferred, Iterable<Locale> supported) {
    return (preferred ?? const <Locale>[])
            .expand(
              (p) => supported.where((l) => l.languageCode == p.languageCode),
            )
            .firstOrNull ??
        const Locale('ru');
  }

  // Activate only the locale actually loaded by Flutter. It may differ from
  // the device language while a manual override is in effect.
  Widget buildLocalized(BuildContext context, Widget? child) {
    final locale = Localizations.localeOf(context);
    setUiLanguage(locale.languageCode);
    Intl.defaultLocale = locale.toString();
    return child!;
  }

  String get label => languageNames[uiLanguage]!;
}
