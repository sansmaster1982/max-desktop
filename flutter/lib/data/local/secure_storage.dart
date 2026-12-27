import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import 'dark_outbox_policy.dart';

part 'account_book.dart';
part 'desktop_draft.dart';

class SecureStorage {
  SecureStorage([
    FlutterSecureStorage? backend,
    this._draftDirectory = getApplicationSupportDirectory,
  ]) : _backend =
           backend ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(encryptedSharedPreferences: true),
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.unlocked_this_device,
             ),
           );

  final FlutterSecureStorage _backend;
  final Future<Directory> Function() _draftDirectory;

  static const _protectionKey = 'maxim_device_protection_v1';

  Future<String?> readDeviceProtection() async {
    if (Platform.isIOS &&
        await _backend.isCupertinoProtectedDataAvailable() == false) {
      throw StateError('Protected data unavailable');
    }
    final value = await _backend.read(key: _protectionKey);
    if (value == null && await _backend.containsKey(key: _protectionKey)) {
      throw StateError('Unreadable device protection settings');
    }
    return value;
  }

  Future<void> writeDeviceProtection(String value) async {
    await _backend.write(key: _protectionKey, value: value);
    if (await readDeviceProtection() != value) {
      throw StateError('Device protection settings were not saved');
    }
  }

  static const _passwordPrefix = 'maxim_dm_password_';
  static const _passwordOptions = IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  );

  /// A push can create a placeholder before LOGIN identifies a dialog.
  /// An existing verifier encrypts its original key, so never just rename it.
  Future<String> darkBinding(
    int owner,
    int chatId,
    bool group,
    int? peer, {
    Iterable<int> aliases = const [],
  }) async {
    final scoped = DarkOutboxPolicy.binding(owner, chatId, true, null);
    if (group) return scoped;
    if (peer == null || peer <= 0) {
      throw StateError('Адресат не подтверждён');
    }
    final direct = DarkOutboxPolicy.binding(owner, chatId, false, peer);
    String? legacy;
    for (final id in {chatId, ...aliases}) {
      final candidate = DarkOutboxPolicy.binding(owner, id, true, null);
      if (!await darkRequired(candidate)) continue;
      if (legacy != null) throw StateError('Несколько настроек Dark Message');
      legacy = candidate;
    }
    if (legacy == null) return direct;
    if (await darkRequired(direct)) {
      throw StateError('Неоднозначные настройки Dark Message');
    }
    return legacy;
  }

  Future<bool> darkRequired(String binding) async {
    final verifier = await _backend.read(
      key: binding,
      iOptions: const IOSOptions(
        accessibility: KeychainAccessibility.first_unlock,
      ),
    );
    // Never infer an ordinary chat from an orphaned password.
    if (verifier == null &&
        await _backend.containsKey(
          key: '$_passwordPrefix$binding',
          iOptions: _passwordOptions,
        )) {
      throw StateError('Неполные настройки Dark Message');
    }
    return verifier != null;
  }

  Future<bool> hasDarkPassword(String binding) => _backend.containsKey(
    key: '$_passwordPrefix$binding',
    iOptions: _passwordOptions,
  );

  Future<String?> readDarkPassword(String binding) => _backend.read(
    key: '$_passwordPrefix$binding',
    iOptions: _passwordOptions,
  );

  Future<void> writeDarkPassword(String binding, String? password) =>
      _backend.write(
        key: '$_passwordPrefix$binding',
        value: password,
        iOptions: _passwordOptions,
      );

  // Старые записи Keychain могли иметь другой атрибут доступности.
  // Ограничиваем удаление именем ключа без фильтра по этому атрибуту.
  Future<void> _delete(String key) => _backend.delete(
    key: key,
    iOptions: const IOSOptions(accessibility: null),
  );

  static const _accountsKey = 'maxim_accounts_v1';

  Future<_AccountBook?> _book() async {
    final value = await _backend.read(key: _accountsKey);
    return value == null ? null : _AccountBook.decode(value);
  }

  Future<void> _save(_AccountBook book) =>
      _backend.write(key: _accountsKey, value: book.encode());

  // Serialize profile edits, session revocation and switching within this scope.
  Future<void> _writes = Future.value();
  Future<void> _change(Future<void> Function() action) {
    final next = _writes.then((_) => action());
    _writes = next.catchError((Object _) {});
    return next;
  }

  Future<List<AccountSummary>> savedAccounts() async {
    final book = await _book();
    if (book == null) return const [];
    return List.unmodifiable(book.entries.values.map((v) => v.summary));
  }

  Future<StoredLogin?> activeLogin() async {
    final book = await _book();
    if (book != null) {
      final selected = book.selected;
      if (selected == null) return null;
      return StoredLogin._(book.active, selected.kind, selected.token);
    }
    return _legacyLogin();
  }

  Future<StoredLogin?> _legacyLogin() async {
    final token = await _backend.read(key: AppMeta.secureTokenKey);
    if (token == null || token.isEmpty) return null;
    final raw = await _backend.read(key: AppMeta.prefMyUserIdKey);
    final owner = raw == null ? null : int.tryParse(raw);
    if (raw != null && (owner == null || owner <= 0)) {
      throw const FormatException('Invalid account ID');
    }
    return StoredLogin._(
      owner,
      await _backend.read(key: AppMeta.tokenKindKey),
      token,
    );
  }

  Future<void> _clearLegacy() async {
    await deleteToken();
    await deleteMyUserId();
    await _delete(AppMeta.tokenKindKey);
    await _delete('last_synced_account_id');
  }

  /// Called after the login response verifies the owner. Existing single
  /// sessions migrate here on their first successful restore, not at startup.
  Future<void> saveAccount({
    required int id,
    required String kind,
    required String token,
    String? name,
    String? phone,
  }) => _change(() async {
    final book = await _book();
    final entries = {...?book?.entries};
    if (book == null) {
      // A new login may follow an interrupted first restore after the update.
      // Keep the previous verified owner instead of overwriting its session.
      final old = await _legacyLogin();
      final owner = old?.owner;
      if (old != null && owner != null && owner != id && old.kind != null) {
        entries[owner] = _SavedLogin(
          AccountSummary(id: owner, name: '', phone: ''),
          old.kind!,
          old.token,
        );
      }
    }
    final previous = entries[id];
    // During "Add account" the first profile is intentionally unselected.
    // Confirming the QR from that same profile must not replace its mobile
    // login with a web login. Check inside the serialized write.
    if (book != null &&
        book.active == null &&
        previous != null &&
        previous.kind != 'web' &&
        kind == 'web') {
      throw const MobileAccountAlreadySaved();
    }
    if (previous == null && entries.length >= 2) {
      throw const AccountLimitReached();
    }
    final title = _safeName(name);
    final mask = _safePhone(phone);
    final summary = AccountSummary(
      id: id,
      name: title.isEmpty ? previous?.summary.name ?? '' : title,
      phone: mask.isEmpty ? previous?.summary.phone ?? '' : mask,
    );
    if (book?.active == id &&
        previous != null &&
        previous.kind == kind &&
        previous.token == token &&
        summary.name == previous.summary.name &&
        summary.phone == previous.summary.phone) {
      return;
    }
    entries[id] = _SavedLogin(summary, kind, token);
    await _save(_AccountBook(id, entries));
    if (book == null) await _clearLegacy();
  });

  Future<void> renameActiveAccount(int owner, String name) => _change(() async {
    final book = await _book();
    if (book == null || book.active != owner) return;
    final old = book.entries[owner]!;
    final summary = AccountSummary(
      id: owner,
      name: _safeName(name),
      phone: old.summary.phone,
    );
    await _save(
      _AccountBook(owner, {
        ...book.entries,
        owner: _SavedLogin(summary, old.kind, old.token),
      }),
    );
  });

  /// A null selection opens the ordinary login screen without signing out.
  Future<void> selectAccount(int? id, {required int? expected}) =>
      _change(() async {
        final book = await _book();
        if (book == null ||
            book.active != expected ||
            (id == null && (book.active == null || book.entries.length >= 2)) ||
            (id != null && !book.entries.containsKey(id))) {
          throw StateError('Unavailable profile');
        }
        await _save(_AccountBook(id, book.entries));
      });

  Future<String?> readToken() async {
    final book = await _book();
    if (book != null) return book.selected?.token;
    return _backend.read(key: AppMeta.secureTokenKey);
  }

  Future<void> writeToken(String token) =>
      _backend.write(key: AppMeta.secureTokenKey, value: token);
  Future<void> deleteToken() => _delete(AppMeta.secureTokenKey);

  Future<int?> readMyUserId() async {
    final book = await _book();
    if (book != null) return book.active;
    final v = await _backend.read(key: AppMeta.prefMyUserIdKey);
    if (v == null) return null;
    return int.tryParse(v);
  }

  Future<void> writeMyUserId(int id) =>
      _backend.write(key: AppMeta.prefMyUserIdKey, value: '$id');
  Future<void> deleteMyUserId() => _delete(AppMeta.prefMyUserIdKey);

  /// Тип устройства при выдаче токена: web, ios или android.
  Future<String?> readTokenKind() async {
    final book = await _book();
    if (book != null) return book.selected?.kind;
    return _backend.read(key: AppMeta.tokenKindKey);
  }

  Future<void> writeTokenKind(String kind) =>
      _backend.write(key: AppMeta.tokenKindKey, value: kind);

  /// Идентификатор установки сохраняется между сеансами.
  Future<String> readOrCreateDeviceId() async {
    final existing = await _backend.read(key: AppMeta.deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final created = const Uuid().v4();
    await _backend.write(key: AppMeta.deviceIdKey, value: created);
    return created;
  }

  /// Сброс deviceId — только для явного «отвязать устройство». В обычный
  /// wipe() при logout НЕ входит.
  Future<void> deleteDeviceId() => _delete(AppMeta.deviceIdKey);

  /// Keeping remembered chat passwords is a one-time choice at sign-out.
  /// It never keeps a login token, a draft or a password held only in memory.
  Future<void> wipe({int? keepDarkPasswordsFor}) => _change(() async {
    final book = await _book();
    final owner = book == null ? await readMyUserId() : book.active;
    if (keepDarkPasswordsFor != null &&
        (owner != keepDarkPasswordsFor || keepDarkPasswordsFor <= 0)) {
      throw StateError('Account changed during sign-out');
    }
    if (book != null && owner != null) {
      // An empty list is intentional. Even after an interrupted migration
      // we must never fall back to a legacy session that has been logged out.
      await _save(_AccountBook(null, {...book.entries}..remove(owner)));
    }
    await _clearLegacy();
    if (owner == null || owner <= 0) return;
    // Keep the verifiers: signing out must never turn off chat encryption.
    final entries = await _backend.readAll(iOptions: _passwordOptions);
    if (keepDarkPasswordsFor == null) {
      for (final key in entries.keys.toList()) {
        if (key.startsWith('${_passwordPrefix}maxim_dm_v1_${owner}_')) {
          await _delete(key);
        }
      }
    }
    if (entries.containsKey('${DesktopDraft._prefix}$owner')) {
      await DesktopDraft._wipe(this, owner);
    }
  });
}
