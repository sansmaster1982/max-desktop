import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/device_auth.dart';
import '../data/local/secure_storage.dart';
import '../l10n/strings.dart';
import 'providers.dart';

final deviceAuthProvider = Provider<DeviceAuth>(
  (ref) => const SystemDeviceAuth(),
);

final deviceProtectionProvider = ChangeNotifierProvider<DeviceProtection>((
  ref,
) {
  final protection = DeviceProtection(
    storage: ref.watch(secureStorageProvider),
    auth: ref.watch(deviceAuthProvider),
  );
  unawaited(protection.load());
  return protection;
});

/// One local policy for all profiles. The binding already includes the owner.
/// A missing record is a fresh install; unreadable records must never opt out.
class DeviceProtection extends ChangeNotifier {
  DeviceProtection({required SecureStorage storage, required DeviceAuth auth})
    : _storage = storage,
      _auth = auth;

  final SecureStorage _storage;
  final DeviceAuth _auth;
  static const delays = [0, 60, 300, 900];
  bool _disposed = false;
  bool _ready = false;
  bool _failed = false;
  bool _locked = true;
  bool _busy = false;
  bool _appLock = false;
  bool _confirmResume = false;
  int _seconds = 0;
  Map<String, bool> _chats = {};
  String? _error;
  Future<void>? _loading;
  Timer? _deadline;
  DateTime? _awaySince;
  bool _hidden = false;
  bool _inPrompt = false;
  bool _lockPending = false;
  Completer<void>? _foreground;

  bool get ready => _ready;
  bool get failed => _failed;
  bool get locked => _locked;
  bool get busy => _busy;
  bool get appLock => _appLock;
  bool get confirmResume => _confirmResume;
  int get timeoutSeconds => _seconds;
  String? get error => _error == null ? null : uiText(_error!);
  bool get obscured =>
      !ready || locked || (appLock && (_hidden || _lockPending));
  bool get canPrompt => !_disposed && ready && !busy && !_hidden;

  String _id(String binding) => sha256.convert(utf8.encode(binding)).toString();
  bool? overrideFor(String binding) => _chats[_id(binding)];
  bool requiresResume(String binding) => overrideFor(binding) ?? confirmResume;

  Future<void> load() {
    if (_disposed || ready) return Future.value();
    return _loading ??= _restore().whenComplete(() => _loading = null);
  }

  Future<void> _restore() async {
    try {
      final raw = await _storage.readDeviceProtection();
      if (_disposed) return;
      if (raw != null) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final app = data['app'] as bool;
        final resume = data['resume'] as bool;
        final seconds = data['seconds'] as int;
        final chats = Map<String, bool>.from(data['chats'] as Map);
        if (!delays.contains(seconds) ||
            chats.keys.any((key) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(key))) {
          throw const FormatException();
        }
        _appLock = app;
        _confirmResume = resume;
        _seconds = seconds;
        _chats = chats;
      }
      _locked = _appLock;
      _ready = true;
      _failed = false;
      _error = null;
    } catch (_) {
      _failed = true;
      _error =
          'Не удалось прочитать настройки защиты. Разблокируйте устройство и повторите попытку.';
    }
    if (!_disposed) notifyListeners();
  }

  /// Never cache a successful OS prompt or share it between two actions.
  Future<bool> _verify(String reason) async {
    _inPrompt = true;
    var verified = false;
    try {
      final result = await _auth.verify(uiText(reason));
      // Android can host the device PIN in its own activity. Its result may
      // arrive just before Flutter's resumed notification.
      if (_hidden && !_disposed && result == DeviceAuthResult.verified) {
        _foreground = Completer<void>();
        await _foreground!.future.timeout(const Duration(seconds: 3));
      }
      if (_disposed || _hidden) return false;
      _error = switch (result) {
        DeviceAuthResult.verified || DeviceAuthResult.canceled => null,
        DeviceAuthResult.unavailable =>
          'Настройте разблокировку устройства и повторите попытку.',
        DeviceAuthResult.failed =>
          'Не удалось подтвердить личность. Повторите попытку.',
      };
      verified = result == DeviceAuthResult.verified;
      return verified;
    } catch (_) {
      _error = 'Не удалось подтвердить личность. Повторите попытку.';
      return false;
    } finally {
      _foreground = null;
      _inPrompt = false;
      if (_lockPending && !verified) _lock();
      _lockPending = false;
    }
  }

  Future<bool> _perform(
    String reason,
    Future<void> Function()? persist, {
    bool open = false,
  }) async {
    if (!canPrompt || locked != open) return false;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      if (!await _verify(reason) || _disposed || _hidden || locked != open) {
        return false;
      }
      if (persist != null) await persist();
      if (_disposed) return false;
      if (open) _locked = false;
      return true;
    } catch (_) {
      _error = 'Не удалось применить настройки.';
      return false;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> unlock() =>
      _perform('Подтвердите вход в MAXIM', null, open: true);

  Future<bool> authorizeResume(String binding) async {
    if (!ready) await load();
    if (!canPrompt || locked || binding.isEmpty) return false;
    if (!requiresResume(binding)) return true;
    return _perform('Подтвердите действие в Dark Message', null);
  }

  /// Reading a single item with a paused password always requires a fresh
  /// prompt, even when the user chose one-tap encryption resumption.
  Future<bool> authorizePreview(String binding) async {
    if (!ready) await load();
    if (binding.isEmpty) return false;
    return _perform('Подтвердите действие в Dark Message', null);
  }

  Future<bool> _update({
    bool? app,
    bool? resume,
    int? seconds,
    Map<String, bool>? chats,
  }) {
    final nextApp = app ?? appLock;
    final nextResume = resume ?? confirmResume;
    final nextSeconds = seconds ?? timeoutSeconds;
    final nextChats = chats ?? _chats;
    return _perform('Подтвердите изменение настроек защиты', () async {
      await _storage.writeDeviceProtection(
        jsonEncode({
          'app': nextApp,
          'resume': nextResume,
          'seconds': nextSeconds,
          'chats': nextChats,
        }),
      );
      if (_disposed) return;
      _appLock = nextApp;
      _confirmResume = nextResume;
      _seconds = nextSeconds;
      _chats = nextChats;
      if (!appLock) {
        _cancelDeadline();
        _locked = false;
      } else if (_hidden) {
        _lock();
      }
    });
  }

  Future<bool> setAppLock(bool value) => _update(app: value);
  Future<bool> setConfirmResume(bool value) => _update(resume: value);
  Future<bool> setTimeoutSeconds(int value) =>
      delays.contains(value) ? _update(seconds: value) : Future.value(false);

  Future<bool> setOverride(String binding, bool? value) {
    if (binding.isEmpty) return Future.value(false);
    final chats = {..._chats};
    if (value == null) {
      chats.remove(_id(binding));
    } else {
      chats[_id(binding)] = value;
    }
    return _update(chats: chats);
  }

  void _cancelDeadline() {
    _awaySince = null;
    _deadline?.cancel();
    _deadline = null;
  }

  void _lock() {
    _cancelDeadline();
    _locked = true;
  }

  void _expire() {
    // A PIN activity may take MAXIM to the background. Keep it covered
    // until the OS reports success, or lock on cancellation or failure.
    if (_inPrompt) {
      _lockPending = true;
    } else {
      _lock();
    }
  }

  void lifecycle(AppLifecycleState state) {
    if (_disposed) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_hidden) return;
      _hidden = true;
      if (appLock && !locked) {
        if (_seconds == 0 || state == AppLifecycleState.detached) {
          _expire();
        } else {
          _awaySince = DateTime.now();
          _deadline = Timer(Duration(seconds: _seconds), () {
            _expire();
            notifyListeners();
          });
        }
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!_hidden) return;
      _hidden = false;
      if (_foreground?.isCompleted == false) _foreground!.complete();
      // Timers may be suspended by the OS in the background.
      final away = _awaySince;
      if (away != null) {
        final elapsed = DateTime.now().difference(away);
        if (elapsed.isNegative || elapsed.inSeconds >= _seconds) _expire();
      }
      _cancelDeadline();
    } else {
      return;
    }
    if (appLock) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelDeadline();
    if (_foreground?.isCompleted == false) _foreground!.complete();
    super.dispose();
  }
}
