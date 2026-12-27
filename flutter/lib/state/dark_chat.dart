import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../core/dark_message.dart';
import '../core/voice_container.dart';
import '../data/local/dark_outbox_policy.dart';
import '../data/local/secure_storage.dart';
import '../data/max/models/attach.dart';
import '../data/max/models/chat_preview.dart' show isDarkText;
import '../data/max/models/message.dart';
import '../data/max/models/upload_input.dart';

export '../data/max/models/chat_preview.dart' show isDarkText;

bool isDarkFile(MaxAttach file) =>
    file.fileName?.toLowerCase().endsWith('.darkm') == true;

bool isDarkMessage(MaxMessage m) =>
    isDarkText(m.text) || m.attaches.any(isDarkFile);

String darkMessagePreview(String text) =>
    isDarkText(text) ? '🔒 Dark Message' : text;

/// The name is an in-memory label, never a local path for the repository.
/// Protected audio goes straight from memory into the encrypted document.
class VoiceInput extends UploadInput {
  VoiceInput(
    Uint8List recording, {
    required this.protected,
    required int milliseconds,
  }) : bytes = withoutAdtsConfig(recording),
       super(
         path: 'voice.aac',
         fileName: 'voice.aac',
         type: MaxAttachType.audio,
         mimeType: 'audio/aac',
         durationMs: milliseconds,
       );
  final Uint8List bytes;
  final bool protected;
}

class DarkChatError implements Exception {
  const DarkChatError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A declined system prompt does not mean the saved password is damaged.
class DarkResumeCancelled extends DarkChatError {
  DarkResumeCancelled([String? message])
    : super(message ?? uiText("Не подтверждено"));
}

DarkChatError get _changed =>
    DarkChatError(uiText("Настройки чата изменились. Повторите действие."));
DarkChatError get _blocked =>
    DarkChatError(uiText("Отправка заблокирована. Проверьте Dark Message."));
DarkChatError get _storageError => DarkChatError(
  uiText("Не удалось проверить настройки Dark Message. Отправка остановлена."),
);

/// The verifier determines whether encryption is required. An optional
/// device-local password may unlock that policy, never replace it.
class DarkChat extends ChangeNotifier {
  DarkChat({
    required Future<String> Function() binding,
    Future<bool> Function(String)? authorizeResume,
    Future<bool> Function(String)? authorizePreview,
    Future<String> Function(String)? resolveProtectionBinding,
    Future<void> Function(String)? holdUnprotected,
    SecureStorage? desktopStorage,
    FlutterSecureStorage storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    ),
    Future<Directory> Function() cache = getTemporaryDirectory,
  }) : _binding = binding,
       _authorizeResume = authorizeResume,
       _authorizePreview = authorizePreview,
       _resolveProtectionBinding = resolveProtectionBinding,
       _holdUnprotected = holdUnprotected,
       _desktopStorage = desktopStorage,
       _storage = storage,
       _secrets = SecureStorage(storage),
       _cache = cache {
    ready = _load();
  }

  final Future<String> Function() _binding;
  final Future<bool> Function(String)? _authorizeResume;
  final Future<bool> Function(String)? _authorizePreview;
  final Future<String> Function(String)? _resolveProtectionBinding;
  final Future<void> Function(String)? _holdUnprotected;
  final SecureStorage? _desktopStorage;
  DesktopDraft? _draft;
  final FlutterSecureStorage _storage;
  final SecureStorage _secrets;
  final Future<Directory> Function() _cache;
  late final Future<void> ready;
  String? _key;
  String? _protectionBinding;
  String? _verifier;
  String? _phrase;
  bool _remembered = false;
  bool _paused = false;
  bool _disposed = false;
  bool _failed = false;
  bool _changing = false;
  bool _previewing = false;
  bool _previewPromptActive = false;
  int _approvalEpoch = 0;
  bool _sending = false;
  bool _lockedWhileLoading = false;
  Object _revision = Object();
  Future<void> _reads = Future.value();
  Future<void> _textTail = Future.value();
  Completer<void>? _readingPaused;
  // A small, unlocked viewport only. No files, keys or plaintext on disk.
  final _recentText = <String, String>{};
  Timer? _forgetText;
  PreparedDarkText? _nextText;
  Timer? _expireNextText;
  bool _preparingText = false;

  /// Trigger once when the user starts a nonempty protected draft. Neither
  /// draft changes nor typing events are sent to the server.
  Future<void> prepareText(Object revision) async {
    if (!current(revision) ||
        !unlocked ||
        _changing ||
        _readingPaused != null ||
        _preparingText ||
        _nextText != null) {
      return;
    }
    _preparingText = true;
    try {
      final pending = DarkMessage.prepareText(_phrase!);
      _nextText = pending;
      _expireNextText = Timer(const Duration(seconds: 30), _discardNextText);
      await pending.ready;
      if (pending.discarded && identical(pending, _nextText)) {
        _discardNextText();
      }
    } catch (_) {
      // This is optional. Dispatch can still encrypt normally on demand.
      _discardNextText();
    } finally {
      _preparingText = false;
    }
  }

  void cancelPreparation(Object revision) {
    if (current(revision)) _discardNextText();
  }

  PreparedDarkText? _takeNextText() {
    _expireNextText?.cancel();
    _expireNextText = null;
    final value = _nextText;
    _nextText = null;
    return value;
  }

  void _discardNextText() => _takeNextText()?.dispose();

  void pauseReading() {
    _discardNextText();
    if (!_disposed) _readingPaused ??= Completer<void>();
  }

  void resumeReading() {
    _readingPaused?.complete();
    _readingPaused = null;
  }

  void _forgetRecentText() {
    _forgetText?.cancel();
    _forgetText = null;
    _recentText.clear();
  }

  void _keepText(String packet, String plain) {
    if (packet.length > 8192 || plain.length > 4096) return;
    _recentText.remove(packet);
    if (_recentText.length >= 32) {
      _recentText.remove(_recentText.keys.first);
    }
    _recentText[packet] = plain;
    _forgetText ??= Timer(const Duration(minutes: 1), _forgetRecentText);
  }

  String? _cachedText(String packet) {
    final cached = _recentText.remove(packet);
    if (cached != null) _recentText[packet] = cached;
    return cached;
  }

  Object get revision => _revision;
  bool get available => !_disposed && !_failed && _key != null;
  bool get failed => _failed;
  bool get enabled => _verifier != null;
  String? get protectionBinding => available ? _protectionBinding : null;

  DesktopDraft? get desktopDraft => available && !enabled ? _draft : null;

  Future<DesktopDraft?> _openDraft(String key) async {
    if (_desktopStorage != null) return DesktopDraft.open(_desktopStorage, key);
    return defaultTargetPlatform == TargetPlatform.windows
        ? DesktopDraft()
        : null;
  }

  /// Only read from dispatch's delivery callback, after encryption.
  String? get deliveryBinding => enabled && _sending ? _key : null;
  bool get unlocked => _phrase != null && available;
  bool get remembered => _remembered;
  bool get needsRestore => _lockedWhileLoading || (_remembered && !unlocked);
  bool get canResume => available && !enabled && _paused;
  bool get previewPromptActive => _previewPromptActive;
  final _voiceDurations = <String, int>{};
  int? voiceDuration(String? name) => unlocked ? _voiceDurations[name] : null;
  bool get writable => available && (!enabled || unlocked);
  bool get busy => _sending || _changing;

  String get fingerprint {
    if (!unlocked) return '';
    final code = sha256.convert(utf8.encode(_phrase!)).toString().toUpperCase();
    return '${code.substring(0, 4)} ${code.substring(4, 8)}';
  }

  bool current(Object revision) => available && identical(revision, _revision);

  void _refresh() {
    if (_disposed) return;
    _discardNextText();
    _forgetRecentText();
    _revision = Object();
    // Release waiters from the old session even if the app stays hidden.
    if (_readingPaused != null) {
      _readingPaused!.complete();
      _readingPaused = Completer<void>();
    }
    notifyListeners();
  }

  static Future<bool> _matches(
    String key,
    String verifier,
    String phrase,
  ) async {
    try {
      return await DarkMessage.decryptText(verifier, phrase) == key;
    } catch (_) {
      return false;
    }
  }

  DarkChatError _failStorage() {
    _failed = true;
    _phrase = null;
    _remembered = false;
    _refresh();
    return _storageError;
  }

  Future<void> _load() async {
    try {
      final key = await _binding();
      if (_authorizeResume != null || _authorizePreview != null) {
        _protectionBinding = await _resolveProtectionBinding?.call(key) ?? key;
      }
      final verifier = await _storage.read(key: key);
      if (verifier != null && !isDarkText(verifier)) throw _storageError;
      final saved = await _secrets.readDarkPassword(key);
      if (saved != null) {
        if (verifier == null) throw _storageError;
        final valid = await _matches(key, verifier, saved);
        if (_disposed) return;
        // Password verification runs in an isolate. The user may have
        // signed out or locked the chat while it was running.
        if (await _binding() != key ||
            await _storage.read(key: key) != verifier ||
            await _secrets.readDarkPassword(key) != saved) {
          throw _storageError;
        }
        if (_disposed) return;
        if (valid) {
          if (!_lockedWhileLoading) _phrase = saved;
          _remembered = true;
        } else {
          // A stale password must still allow manual recovery.
          await _secrets.writeDarkPassword(key, null);
        }
      }
      if (verifier == null) {
        _paused = await _secrets.hasDarkPassword('${key}_paused');
        _draft = await _openDraft(key);
      }
      _verifier = verifier;
      _key = key;
      _lockedWhileLoading = false;
    } catch (_) {
      _failStorage();
      return;
    }
    _refresh();
  }

  Future<void> _check(Object revision) async {
    if (!current(revision)) throw _changed;
    try {
      if (await _binding() != _key ||
          await _storage.read(key: _key!) != _verifier ||
          ((_remembered || !enabled) &&
              await _secrets.readDarkPassword(_key!) != _phrase)) {
        throw _storageError;
      }
    } catch (_) {
      // A background lock may have cleared the phrase during a read.
      // Cancel the stale operation without invalidating the new revision.
      if (!current(revision)) throw _changed;
      throw _failStorage();
    }
    if (!current(revision)) throw _changed;
  }

  void lockForBackground() {
    // A delayed secure-storage read must not unlock a session after timeout.
    // On resume, the controller will request a fresh validation instead.
    if (!_disposed && !_failed && _key == null) _lockedWhileLoading = true;
    if (_previewing) cancelPendingApproval();
    if (!unlocked && !_changing) return;
    _phrase = null;
    _refresh();
  }

  /// Clear the screen synchronously, even if secure storage is unavailable.
  Future<void> lock() async {
    if (_disposed) return;
    final forget = _remembered;
    _remembered = false;
    lockForBackground();
    if (!forget) return;
    _changing = true;
    try {
      await _savePassword(_revision, null);
    } on DarkChatError {
      // _savePassword already changed the chat to the failed/blocked state.
    } finally {
      _changing = false;
    }
  }

  // Paused passwords use the same per-account secure namespace (including
  // logout cleanup). They never unlock the thread, sends or background retries.
  Future<void> _savePassword(
    Object revision,
    String? password, {
    bool paused = false,
  }) async {
    if (!current(revision)) throw _changed;
    final key = _key!;
    final slot = paused ? '${key}_paused' : key;
    try {
      await _secrets.writeDarkPassword(slot, password);
      if (await _secrets.readDarkPassword(slot) != password ||
          await _binding() != key ||
          !current(revision)) {
        throw _storageError;
      }
      if (paused) {
        _paused = password != null;
      } else {
        _remembered = password != null;
      }
    } catch (_) {
      if (password != null) {
        // Undo a partial write, including a lock or sign-out mid-save.
        try {
          await _secrets.writeDarkPassword(slot, null);
        } catch (_) {
          // Storage is unavailable. Keep the chat blocked.
        }
      }
      throw _failStorage();
    }
  }

  /// A desktop chat can stay alive after another chat replaces its toolbar.
  /// A pending system prompt belongs only to the initiating screen.
  void cancelPendingApproval() => _approvalEpoch++;

  Future<String?> previewSavedText(
    String packet,
    Object revision,
    bool Function() active,
  ) => _previewSaved(
    revision,
    active,
    (phrase) => DarkMessage.decryptText(packet, phrase),
  );

  Future<({String name, Uint8List data})?> previewSavedFile(
    String path,
    Object revision,
    bool Function() active,
  ) => _previewSaved(
    revision,
    active,
    (phrase) => openFile(path, revision, password: phrase),
    discard: (file) => file.data.fillRange(0, file.data.length, 0),
  );

  /// One prompt, one item. Keep the secret out of chat state and the text
  /// cache. A failed preview leaves the manual password route unchanged.
  Future<T?> _previewSaved<T extends Object>(
    Object revision,
    bool Function() active,
    Future<T> Function(String) read, {
    void Function(T)? discard,
  }) async {
    final authorize = _authorizePreview;
    final key = _key;
    final binding = protectionBinding;
    if (authorize == null || key == null || binding == null || _previewing) {
      return null;
    }
    final epoch = _approvalEpoch;
    final slot = '${key}_paused';
    bool valid() =>
        current(revision) &&
        canResume &&
        !_changing &&
        _readingPaused == null &&
        _approvalEpoch == epoch &&
        _key == key &&
        protectionBinding == binding &&
        active();
    Future<bool> sameChat() async =>
        valid() &&
        await _binding() == key &&
        !await _secrets.darkRequired(key) &&
        valid();

    _previewing = true;
    T? pending;
    try {
      if (!await sameChat() ||
          !await _secrets.hasDarkPassword(slot) ||
          !valid()) {
        return null;
      }
      _previewPromptActive = true;
      try {
        if (!await authorize(binding)) return null;
      } finally {
        _previewPromptActive = false;
      }
      if (!await sameChat()) return null;
      final saved = await _secrets.readDarkPassword(slot);
      if (saved == null || !valid()) return null;
      final record = jsonDecode(saved) as Map;
      final phrase = record['phrase'] as String;
      final verifier = record['verifier'] as String;
      if (record['key'] != key ||
          !isDarkText(verifier) ||
          !await _matches(key, verifier, phrase) ||
          !valid()) {
        return null;
      }
      pending = await read(phrase);
      if (!await sameChat() ||
          await _secrets.readDarkPassword(slot) != saved ||
          !valid()) {
        return null;
      }
      final result = pending;
      pending = null;
      return result;
    } catch (_) {
      return null;
    } finally {
      _previewing = false;
      if (pending != null) discard?.call(pending);
    }
  }

  /// Run under _changing, before reading, replacing or deleting a paused
  /// credential. The account or chat may change while the system UI is open.
  Future<void> _checkResume(
    Object revision, {
    bool offerPassword = false,
  }) async {
    final epoch = _approvalEpoch;
    await _check(revision);
    final authorize = _authorizeResume;
    if (authorize == null) return;
    final binding = protectionBinding;
    if (binding == null || !current(revision)) throw _changed;
    if (epoch != _approvalEpoch) throw _changed;
    final bool approved;
    try {
      approved = await authorize(binding);
    } on DarkChatError catch (error) {
      if (!offerPassword) rethrow;
      throw DarkResumeCancelled(error.message);
    }
    await _check(revision);
    if (epoch != _approvalEpoch || binding != protectionBinding) throw _changed;
    if (!approved) throw DarkResumeCancelled();
  }

  Future<void> forgetPaused(Object revision) async {
    if (!canResume || busy) throw _blocked;
    _changing = true;
    try {
      await _checkResume(revision);
      await _savePassword(revision, null, paused: true);
    } finally {
      _changing = false;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> resumeEncryption(Object revision) => _resume(revision);

  /// Only the actual password of the paused chat is an alternative to the
  /// device prompt. It cannot change the password or remove any protection.
  Future<void> resumeWithPassword(Object revision, String password) =>
      _resume(revision, password: password);

  Future<void> _resume(Object revision, {String? password}) async {
    if (!canResume || busy) throw _blocked;
    if (password != null &&
        (password.trim().isEmpty || utf8.encode(password).length > 131072)) {
      throw DarkChatError(uiText("Проверьте пароль."));
    }
    final epoch = _approvalEpoch;
    _changing = true;
    final String phrase;
    final String verifier;
    try {
      if (password == null) {
        await _checkResume(revision, offerPassword: true);
      } else {
        await _check(revision);
      }
      if (!current(revision) || epoch != _approvalEpoch) throw _changed;
      final key = _key!;
      final saved = await _secrets.readDarkPassword('${key}_paused');
      if (saved == null || !current(revision)) throw _changed;
      final record = jsonDecode(saved) as Map;
      phrase = password ?? record['phrase'] as String;
      verifier = record['verifier'] as String;
      if (record['key'] != key ||
          !isDarkText(verifier) ||
          !await _matches(key, verifier, phrase)) {
        if (password == null) throw _changed;
        throw DarkChatError(
          uiText("Неверный пароль или повреждены настройки."),
        );
      }
      if (await _secrets.readDarkPassword('${key}_paused') != saved ||
          epoch != _approvalEpoch ||
          !current(revision) ||
          !_paused) {
        throw _changed;
      }
    } finally {
      _changing = false;
    }
    // It is the same authenticated verifier for this binding and password.
    // Creating another one would run the expensive derivation twice per tap.
    await _configure(revision, phrase, remember: true, restored: verifier);
  }

  Future<void> setRemembered(Object revision, bool value) async {
    if (!unlocked || busy) throw _blocked;
    _changing = true;
    try {
      await _check(revision);
      await _savePassword(revision, value ? _phrase : null);
    } finally {
      _changing = false;
    }
    if (!_disposed) notifyListeners();
  }

  Future<String> exportQr(Object revision, String title, String pin) async {
    if (!unlocked || busy) throw _blocked;
    await _check(revision);
    final packet = await DarkChatQr.encode(
      DarkChatQr.safeTitle(title),
      _phrase!,
      pin,
    );
    await _check(revision);
    return packet;
  }

  /// Unlocking verifies the existing password. Changing or disabling
  /// protection always requires an already unlocked chat.
  Future<void> configure(
    Object revision,
    String? phrase, {
    bool remember = false,
  }) => _configure(revision, phrase, remember: remember);

  Future<void> _configure(
    Object revision,
    String? phrase, {
    required bool remember,
    String? restored,
  }) async {
    if (!current(revision) || busy) throw _changed;
    if (restored != null && (!canResume || phrase == null)) throw _changed;
    if (phrase == null && !unlocked) throw _blocked;
    if (phrase != null &&
        (phrase.trim().isEmpty || utf8.encode(phrase).length > 131072)) {
      throw DarkChatError(uiText("Проверьте пароль."));
    }
    final binding = _key!;
    if (!DarkOutboxPolicy.acquire(binding)) {
      throw DarkChatError(
        uiText("Дождитесь окончания отправки и повторите действие."),
      );
    }
    _changing = true;
    try {
      // The saved-password path already verified this same revision. Manual
      // entry, generation and QR import must respect the same policy.
      if (!enabled && restored == null) {
        await _checkResume(revision);
      } else {
        await _check(revision);
      }
      final key = _key!;
      final unlocking = enabled && !unlocked;
      var verifier = _verifier;
      if (unlocking) {
        if (!await _matches(key, verifier!, phrase!)) {
          throw DarkChatError(
            uiText("Неверный пароль или повреждены настройки."),
          );
        }
      } else if (restored != null) {
        verifier = restored;
      } else {
        verifier =
            phrase == null ? null : await DarkMessage.encryptText(key, phrase);
      }
      await _check(revision);
      // Persist the hold before publishing a new verifier. Also do this on
      // disable for an upgraded chat which has never drained on this version.
      if (!unlocking && _holdUnprotected != null) {
        try {
          await _holdUnprotected(key);
        } catch (_) {
          throw DarkChatError(
            uiText("Не удалось проверить очередь. Настройки не изменены."),
          );
        }
        await _check(revision);
      }
      final keep = phrase == null && remember;
      if (keep) {
        // Verify the durable copy before removing either active credential.
        await _savePassword(
          revision,
          jsonEncode({'key': key, 'verifier': _verifier!, 'phrase': _phrase!}),
          paused: true,
        );
        await _check(revision);
      }
      // An active password without its verifier must always block open sends.
      if (_remembered && (phrase == null || !remember)) {
        await _savePassword(revision, null);
      }
      if (!unlocking) {
        try {
          if (!enabled && _draft != null) {
            await _draft!.discard();
            _draft = null;
            await _check(revision);
          }
          await _storage.write(key: key, value: verifier);
          if (await _storage.read(key: key) != verifier || !current(revision)) {
            throw _storageError;
          }
          // Explicitly disabling a legacy chat-scoped verifier restores the
          // canonical peer key. Never assume the new scope is unprotected.
          if (verifier == null) {
            final resolved = await _binding();
            if (resolved != key) {
              if ((_protectionBinding != null &&
                      resolved != _protectionBinding) ||
                  await _secrets.darkRequired(resolved) ||
                  !current(revision)) {
                throw _storageError;
              }
              _key = resolved;
            }
            if (keep && resolved != key) {
              final pausedVerifier = await DarkMessage.encryptText(
                resolved,
                _phrase!,
              );
              await _savePassword(
                revision,
                jsonEncode({
                  'key': _key,
                  'verifier': pausedVerifier,
                  'phrase': _phrase!,
                }),
                paused: true,
              );
              await _secrets.writeDarkPassword('${key}_paused', null);
            }
            _draft = await _openDraft(_key!);
          }
          _verifier = verifier;
        } catch (_) {
          throw _failStorage();
        }
      }
      if (remember && phrase != null) await _savePassword(revision, phrase);
      if (!keep && !unlocking) {
        await _savePassword(revision, null, paused: true);
      }
      if (!current(revision)) throw _changed;
      _phrase = phrase;
      _refresh();
    } finally {
      DarkOutboxPolicy.release(binding);
      _changing = false;
    }
  }

  /// Preserve the order of quick presses across chat navigation. Capture the
  /// original revision now, then re-check it in dispatch for every queued item.
  /// Only the repository may persist a message (after protection is applied).
  Future<void> queueText({
    required Object revision,
    required String text,
    required bool ordinaryOnly,
    required Future<void> Function(String) deliver,
  }) {
    final result = _textTail.then(
      (_) => dispatch(
        revision: revision,
        text: text,
        ordinaryOnly: ordinaryOnly,
        deliver: (body, _) => deliver(body),
      ),
    );
    // Each caller observes its own error. One failure cannot poison the queue.
    _textTail = result.catchError((Object _) {});
    return result;
  }

  /// Always call the repository with the prepared values, including on
  /// offline sends. Check account and policy again *after* expensive work.
  Future<void> dispatch({
    required Object revision,
    required String text,
    List<UploadInput> inputs = const [],
    ({DarkChat chat, Object revision})? relaySource,
    bool ordinaryOnly = false,
    required Future<void> Function(String, List<UploadInput>) deliver,
  }) async {
    if (!current(revision) || busy || !writable) throw _blocked;
    if (enabled && ordinaryOnly) {
      throw DarkChatError(
        uiText("Ответы, пересылка и правка недоступны в Dark Message."),
      );
    }
    final voice = inputs.whereType<VoiceInput>().firstOrNull;
    final image = inputs.whereType<ClipboardImageInput>().firstOrNull;
    if (image != null &&
        (image.protected != enabled ||
            inputs.length != 1 ||
            image.bytes.isEmpty ||
            image.bytes.length > ClipboardImageInput.maxBytes)) {
      throw _blocked;
    }
    if (voice != null &&
        (voice.protected != enabled ||
            inputs.length != 1 ||
            voice.bytes.isEmpty ||
            voice.bytes.length > DarkMessage.maxFileBytes)) {
      throw _blocked;
    }
    File? temporary;
    TemporaryUploadInput? prepared;
    final binding = _key!;
    if (!DarkOutboxPolicy.beginDelivery(binding)) throw _changed;
    _sending = true;
    try {
      var body = text;
      var files = inputs;
      if (enabled) {
        final phrase = _phrase!;
        if (text.isNotEmpty && inputs.isNotEmpty) {
          throw DarkChatError(
            uiText("Отправьте подпись отдельным сообщением."),
          );
        }
        if (utf8.encode(text).length + 46 > 3072) {
          throw DarkChatError(
            uiText("Слишком длинное сообщение. Разделите его на части."),
          );
        }
        try {
          if (text.isNotEmpty) {
            final prepared = _takeNextText();
            if (prepared != null) await prepared.ready;
            if (!current(revision)) {
              prepared?.dispose();
              throw _changed;
            }
            body =
                prepared == null || prepared.discarded
                    ? await DarkMessage.encryptText(text, phrase)
                    : await prepared.seal(text);
          }
          files = [];
          for (final input in inputs) {
            if (!current(revision)) throw _changed;
            files.add(await _protectFile(input, phrase, relaySource));
          }
        } on DarkChatError {
          rethrow;
        } catch (_) {
          throw DarkChatError(
            uiText("Не удалось зашифровать. Проверьте файл и пароль."),
          );
        }
      } else if (image != null) {
        await _check(revision);
        final file = File(
          p.join((await _cache()).path, 'paste-${const Uuid().v4()}.png'),
        );
        await file.create(exclusive: true);
        temporary = file;
        await file.writeAsBytes(image.bytes, flush: true);
        prepared = PastedPhotoInput(file.path);
        files = [prepared];
      } else if (voice != null) {
        await _check(revision);
        final file = File(
          p.join((await _cache()).path, 'voice-${const Uuid().v4()}.aac'),
        );
        await file.create(exclusive: true);
        temporary = file;
        await file.writeAsBytes(voice.bytes, flush: true);
        prepared = RecordedVoiceInput(
          path: file.path,
          durationMs: voice.durationMs,
        );
        files = [prepared];
      }
      await _check(revision);
      if (relaySource != null &&
          !relaySource.chat.current(relaySource.revision)) {
        throw _changed;
      }
      // The local echo can be rendered as soon as delivery starts. Only
      // reuse the exact packet we sealed in this unlocked session.
      if (unlocked && text.isNotEmpty && body != text) _keepText(body, text);
      await deliver(body, files);
    } finally {
      _sending = false;
      DarkOutboxPolicy.endDelivery(binding);
      if (temporary != null &&
          prepared?.retained != true &&
          await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  Future<UploadInput> _protectFile(
    UploadInput input,
    String phrase,
    ({DarkChat chat, Object revision})? source,
  ) async {
    final original = p.basename(input.path);
    final relay = original.toLowerCase().endsWith('.darkm');
    final Uint8List encrypted;
    if (relay && source != null && !identical(source.chat, this)) {
      // Only between two unlocked chats. Never stage the opened file on disk.
      final opened = await source.chat.openFile(input.path, source.revision);
      try {
        encrypted = await DarkMessage.encryptDocument(
          opened.name,
          opened.data,
          phrase,
        );
        if (!source.chat.current(source.revision)) throw _changed;
      } finally {
        opened.data.fillRange(0, opened.data.length, 0);
      }
    } else {
      final data =
          input is VoiceInput
              ? input.bytes
              : input is ClipboardImageInput
              ? input.bytes
              : await _readBounded(
                input.path,
                relay ? DarkMessage.maxPayloadBytes : DarkMessage.maxFileBytes,
              );
      if (relay) {
        await DarkMessage.validateEnvelope(data, phrase);
        encrypted = data;
      } else {
        encrypted = await DarkMessage.encryptDocument(original, data, phrase);
      }
    }
    // The uploader persists this path for local playback and retries.
    final name = 'DM-${const Uuid().v4()}.darkm';
    final file = File(p.join((await _cache()).path, name));
    await file.create(exclusive: true);
    await file.writeAsBytes(encrypted, flush: true);
    if (!_disposed && input is VoiceInput && input.durationMs != null) {
      _voiceDurations[name] = input.durationMs!;
    }
    return UploadInput(
      path: file.path,
      fileName: name,
      type: MaxAttachType.file,
      mimeType: 'application/octet-stream',
    );
  }

  static Future<Uint8List> _readBounded(String path, int limit) async {
    final file = File(path);
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file || before.size > limit) {
      throw DarkChatError(uiText("Выберите доступный файл размером до 64 МБ."));
    }
    final stream = await file.open();
    try {
      final data = await stream.read(before.size);
      final after = await file.stat();
      if (data.length != before.size ||
          after.size != before.size ||
          after.modified != before.modified) {
        throw DarkChatError(uiText("Файл изменился. Выберите его снова."));
      }
      return data;
    } finally {
      await stream.close();
    }
  }

  // One expensive password derivation at a time for visible bubbles.
  Future<String?> reveal(
    String packet,
    Object revision,
    bool Function() visible,
  ) {
    bool allowed() => current(revision) && unlocked && visible();
    // A visible cache hit must not queue behind expensive new messages.
    // Check the session again on delivery, including a synchronous lock.
    if (_readingPaused == null && _recentText.containsKey(packet)) {
      return Future.microtask(() {
        if (!allowed()) return null;
        if (_readingPaused == null) {
          final cached = _cachedText(packet);
          if (cached != null) return cached;
        }
        return reveal(packet, revision, visible);
      });
    }
    final result = _reads.then((_) async {
      if (!allowed()) return null;
      while (_readingPaused != null) {
        await _readingPaused!.future;
        if (!allowed()) return null;
      }
      // Check inside the serial queue so duplicate requests share one read.
      final cached = _cachedText(packet);
      if (cached != null) return cached;
      try {
        final plain = await DarkMessage.decryptText(packet, _phrase!);
        // A row can be rebuilt while reading. Its replacement can reuse the
        // result, but the detached widget must not receive the plaintext.
        if (!current(revision) || !unlocked) return null;
        _keepText(packet, plain);
        return visible() ? plain : null;
      } catch (_) {
        // Never render a codec exception, which could contain user data.
      }
      return null;
    });
    _reads = result.then<void>((_) {});
    return result;
  }

  Future<({String name, Uint8List data})> openFile(
    String path,
    Object revision, {
    String? password,
  }) async {
    if (!current(revision) || !writable || (password == null && !unlocked)) {
      throw _blocked;
    }
    final payload = await _readBounded(path, DarkMessage.maxPayloadBytes);
    if (!current(revision)) throw _changed;
    final document = await DarkMessage.decryptDocument(
      payload,
      password ?? _phrase!,
    );
    if (!current(revision)) {
      document.data.fillRange(0, document.data.length, 0);
      throw _changed;
    }
    return document;
  }

  @override
  void dispose() {
    _discardNextText();
    _forgetRecentText();
    _voiceDurations.clear();
    _disposed = true;
    resumeReading();
    _phrase = null;
    _remembered = false;
    super.dispose();
  }
}
