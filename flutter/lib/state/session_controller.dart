import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../core/errors.dart';
import '../core/sms_diagnostic.dart';
import '../data/local/secure_storage.dart'
    show AccountSummary, AccountLimitReached, MobileAccountAlreadySaved;
import '../data/max/max_client.dart';
import '../data/repositories/auth_repository.dart';
import '../data/repositories/qr_login_attempt.dart';
import 'providers.dart';

export '../data/local/secure_storage.dart' show AccountSummary;

enum SessionStatus { loading, signedOut, signedIn }

enum QrPhase { preparing, waiting, verifying, password, failed, stopping }

class SessionState {
  final SessionStatus status;
  final bool restartScope;
  final AuthState authFlow;
  final String? phone;
  final String? _error;
  final String? phoneError;
  final AuthIssue? requestIssue;
  final SmsDiagnostic? smsDiagnostic;
  String? get error => requestIssue?.description ?? phoneError ?? _error;
  final bool canRetryRestore;
  final bool canRetrySmsCode;
  final QrPhase? qrPhase;
  final String? qrLink;
  final DateTime? qrExpires;

  const SessionState({
    required this.status,
    this.restartScope = false,
    this.authFlow = AuthState.unauthenticated,
    this.phone,
    String? error,
    this.phoneError,
    this.requestIssue,
    this.smsDiagnostic,
    this.canRetryRestore = false,
    this.canRetrySmsCode = false,
    this.qrPhase,
    this.qrLink,
    this.qrExpires,
  }) : _error = error;
}

class SessionController extends Notifier<SessionState> {
  SessionController({this.initial});

  final SessionState? initial;
  late AuthRepository _repo;
  bool _disposed = false;
  bool _closing = false;
  Completer<void>? _pendingAuth;
  QrLoginAttempt? _qr;
  final _smsWait = ValueNotifier<int>(0);
  ValueListenable<int> get smsWait => _smsWait;
  Timer? _smsTimer;

  @override
  SessionState build() {
    _repo = ref.read(authRepositoryProvider);
    _repo.client.onAuthInvalid = () => unawaited(_logout(expired: true));
    ref.onDispose(() {
      _disposed = true;
      _smsTimer?.cancel();
      _smsWait.dispose();
      unawaited(_qr?.cancel());
      _repo.client.onAuthInvalid = null;
    });
    if (initial != null) return initial!;
    Future.microtask(_bootstrap);
    return const SessionState(status: SessionStatus.loading);
  }

  // MAX может отозвать сессию между ответом LOGIN и записью ключа.
  // Выход дожидается записи, а результат отозванного входа не публикуется.
  Future<void> _runAuth(
    Future<SessionState?> Function() operation, {
    bool qr = false,
  }) async {
    if (_disposed || _closing || _pendingAuth != null) return;
    if (!qr && state.qrPhase != null) return;
    final done = _pendingAuth = Completer<void>();
    try {
      final next = await operation();
      if (!_disposed && !_closing && next != null) {
        if (state.status != next.status) ref.invalidate(savedAccountsProvider);
        state = next;
      }
    } finally {
      _pendingAuth = null;
      done.complete();
    }
  }

  Future<void> _bootstrap() => _runAuth(() async {
    try {
      final ok = await _repo.tryRestoreSession();
      return SessionState(
        status: ok ? SessionStatus.signedIn : SessionStatus.signedOut,
      );
    } catch (e) {
      return SessionState(
        status: SessionStatus.signedOut,
        canRetryRestore: e is! InvalidSession,
        error: _humanError(
          e,
          uiText("Не удалось восстановить вход. Попробуйте ещё раз."),
        ),
      );
    }
  });

  Future<void> retryRestore() async {
    if (_disposed ||
        _closing ||
        _pendingAuth != null ||
        state.qrPhase != null ||
        !state.canRetryRestore) {
      return;
    }
    state = const SessionState(status: SessionStatus.loading);
    await _bootstrap();
  }

  Future<void> startQr() => _runAuth(() async {
    if (state.status != SessionStatus.signedOut ||
        state.authFlow != AuthState.unauthenticated ||
        _qr != null ||
        state.qrPhase != null && state.qrPhase != QrPhase.failed) {
      return null;
    }
    final attempt = _qr = QrLoginAttempt(_repo.client);
    return _receiveQr(attempt);
  }, qr: true);

  SessionState _qrState(
    QrPhase phase, {
    String? link,
    DateTime? expires,
    String? error,
  }) => SessionState(
    status: SessionStatus.signedOut,
    authFlow:
        phase == QrPhase.password
            ? AuthState.awaiting2fa
            : AuthState.unauthenticated,
    qrPhase: phase,
    qrLink: link,
    qrExpires: expires,
    error: error,
    canRetryRestore: state.canRetryRestore,
  );

  Future<SessionState?> _receiveQr(
    QrLoginAttempt attempt, {
    String? password,
  }) async {
    bool active() => !_disposed && !_closing && identical(_qr, attempt);
    try {
      state = _qrState(
        password == null ? QrPhase.preparing : QrPhase.verifying,
      );
      if (password == null) await _repo.resetLogin();
      final result =
          password == null
              ? await attempt.receive(
                onCode: (link, expires) {
                  if (active()) {
                    state = _qrState(
                      QrPhase.waiting,
                      link: link,
                      expires: expires,
                    );
                  }
                },
                onApproved: () {
                  if (active()) state = _qrState(QrPhase.verifying);
                },
              )
              : await attempt.confirm(password);
      if (!active()) return null;
      if (password == null && result.passwordTrack != null) {
        return _qrState(QrPhase.password);
      }
      await _repo.completeQr(attempt, result);
      if (!active()) return null;
      _qr = null;
      return const SessionState(status: SessionStatus.signedIn);
    } catch (e) {
      await attempt.cancel();
      if (!active()) return null;
      _qr = null;
      return _qrState(
        QrPhase.failed,
        error:
            attempt.expired
                ? uiText("Срок действия QR-кода истёк.")
                : _humanError(
                  e,
                  uiText("Войти по QR-коду не удалось. Запросите новый код."),
                ),
      );
    }
  }

  Future<void> cancelQr() async {
    if (_disposed ||
        _closing ||
        state.qrPhase == null ||
        state.qrPhase == QrPhase.stopping ||
        _qr?.committing == true) {
      return;
    }
    final attempt = _qr;
    _qr = null;
    final pending = _pendingAuth;
    state = _qrState(QrPhase.stopping);
    await attempt?.cancel();
    await pending?.future;
    if (!_disposed && !_closing && state.qrPhase == QrPhase.stopping) {
      state = SessionState(
        status: SessionStatus.signedOut,
        canRetryRestore: state.canRetryRestore,
      );
    }
  }

  Future<void> resetLogin() => _runAuth(() async {
    final canRetry = state.canRetryRestore;
    await _repo.resetLogin();
    return SessionState(
      status: SessionStatus.signedOut,
      canRetryRestore: canRetry,
    );
  });

  void phoneEdited() {
    if (_disposed ||
        _closing ||
        _pendingAuth != null ||
        state.status != SessionStatus.signedOut ||
        (state.requestIssue == null && state.phoneError == null) ||
        state.qrPhase != null ||
        state.authFlow != AuthState.unauthenticated) {
      return;
    }
    state = SessionState(
      status: SessionStatus.signedOut,
      canRetryRestore: state.canRetryRestore,
    );
  }

  void _pauseSms(Duration delay) {
    if (_disposed || _closing || delay.inSeconds < 1) return;
    _smsTimer?.cancel();
    _smsWait.value = delay.inSeconds;
    _smsTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final left = delay.inSeconds - timer.tick;
      if (left <= 0) timer.cancel();
      // Expiry only enables the button. Never request another SMS here.
      _smsWait.value = left > 0 ? left : 0;
    });
  }

  Future<void> requestSms(String phone) => _runAuth(() async {
    if (_smsWait.value > 0 ||
        state.requestIssue == AuthIssue.requestUpdate ||
        state.status != SessionStatus.signedOut ||
        state.authFlow == AuthState.awaiting2fa) {
      return null;
    }
    // Match the desktop's local +7 trunk prefix. Never rewrite a number
    // with an explicit country code or concatenate a multi-line paste.
    final raw = phone.trim();
    var number = raw;
    if (RegExp(r'^\+?[0-9() .\t\u00a0\u202f-]+$').hasMatch(raw)) {
      number = raw.replaceAll(RegExp(r'[() .\t\u00a0\u202f-]'), '');
      if (RegExp(r'^[78][0-9]{10}$').hasMatch(number)) {
        number = '+7${number.substring(1)}';
      }
    }
    if (!RegExp(r'^\+[1-9]\d{6,14}$').hasMatch(number)) {
      return SessionState(
        status: SessionStatus.signedOut,
        canRetryRestore: state.canRetryRestore,
        phoneError: uiText(
          "Введите номер с кодом страны, например +7 XXX XXX-XX-XX.",
        ),
      );
    }
    if (number.startsWith('+7') && number.length != 12) {
      return SessionState(
        status: SessionStatus.signedOut,
        canRetryRestore: state.canRetryRestore,
        phoneError: uiText(
          "Для номера с кодом +7 укажите 10 цифр после кода страны.",
        ),
      );
    }
    try {
      final retryIn = await _repo.requestSms(number);
      // Without a server delay keep an accidental second tap from
      // invalidating the first code. Only a user action may request another.
      _pauseSms(retryIn ?? const Duration(seconds: 30));
      return SessionState(
        status: SessionStatus.signedOut,
        phone: number,
        authFlow: AuthState.awaitingSms,
      );
    } on MaxAuthFailure catch (e) {
      if (e.retryIn != null) _pauseSms(e.retryIn!);
      return SessionState(
        status: SessionStatus.signedOut,
        requestIssue: e.issue,
        smsDiagnostic: e.smsDiagnostic,
      );
    } catch (e) {
      return SessionState(
        status: SessionStatus.signedOut,
        phoneError: _humanError(
          e,
          uiText(
            "Не удалось запросить код. Проверьте номер и повторите позже.",
          ),
        ),
      );
    }
  });

  Future<void> submitSmsCode(String code) => _runAuth(() async {
    final phone = state.phone;
    if (phone == null || state.authFlow != AuthState.awaitingSms) return null;
    final digits = code.trim();
    if (digits.isEmpty || digits.contains(RegExp(r'[^0-9]'))) {
      return SessionState(
        status: SessionStatus.signedOut,
        authFlow: AuthState.awaitingSms,
        phone: phone,
        error:
            digits.isEmpty
                ? uiText("Введите код для входа.")
                : uiText(
                  "Введите только цифры кода без пробелов. Код не отправлен.",
                ),
      );
    }
    if (digits.length > 6) {
      return SessionState(
        status: SessionStatus.signedOut,
        authFlow: AuthState.awaitingSms,
        phone: phone,
        error: uiText(
          'Код длиннее 6 цифр. Проверьте, не ввели ли вы номер телефона. Код не отправлен.',
        ),
      );
    }
    try {
      final next = await _repo.submitSmsCode(digits);
      return next == AuthState.authenticated
          ? const SessionState(status: SessionStatus.signedIn)
          : SessionState(
            status: SessionStatus.signedOut,
            authFlow: AuthState.awaiting2fa,
            phone: phone,
          );
    } catch (e) {
      // При сбое подключения до отправки код всё ещё можно ввести вручную.
      // После вызова confirmSms нельзя исключить, что MAX уже получил код.
      if (_repo.hasSmsChallenge) {
        return SessionState(
          status: SessionStatus.signedOut,
          authFlow: AuthState.awaitingSms,
          phone: phone,
          canRetrySmsCode: true,
          error: uiText(
            "Код не отправлен. Проверьте подключение и повторите попытку.",
          ),
        );
      }
      await _repo.resetLogin();
      if (e is MaxAuthFailure) {
        final wait = e.retryIn;
        if (!_disposed && wait != null && wait.inSeconds > _smsWait.value) {
          _pauseSms(wait);
        }
        return SessionState(
          status: SessionStatus.signedOut,
          requestIssue: e.issue,
          smsDiagnostic: e.smsDiagnostic,
        );
      }
      return SessionState(
        status: SessionStatus.signedOut,
        phoneError: _humanError(
          e,
          uiText("Не удалось подтвердить код. Запросите новый код."),
        ),
      );
    }
  });

  Future<void> resendSms() async {
    final phone = state.phone;
    if (phone != null) await requestSms(phone);
  }

  Future<void> submit2fa(String password) {
    if (state.qrPhase == QrPhase.password) {
      return _runAuth(() async {
        final attempt = _qr;
        if (attempt == null || password.isEmpty) return null;
        return _receiveQr(attempt, password: password);
      }, qr: true);
    }
    return _runAuth(() async {
      if (password.isEmpty) return null;
      final phone = state.phone;
      try {
        await _repo.submit2fa(password);
        return const SessionState(status: SessionStatus.signedIn);
      } catch (e) {
        return SessionState(
          status: SessionStatus.signedOut,
          authFlow:
              _repo.hasPasswordChallenge
                  ? AuthState.awaiting2fa
                  : AuthState.unauthenticated,
          phone: phone,
          error: _humanError(
            e,
            uiText(
              "Не удалось войти. Проверьте пароль или запросите новый код.",
            ),
          ),
        );
      }
    });
  }

  Future<void> loginWithToken(String token) => _runAuth(() async {
    final t = token.trim();
    if (t.isEmpty) {
      return SessionState(
        status: SessionStatus.signedOut,
        error: uiText("Вставьте токен"),
      );
    }
    if (t.length > 65536 || t.contains(RegExp(r'[\s\x00-\x1F\x7F]'))) {
      return SessionState(
        status: SessionStatus.signedOut,
        error: uiText(
          "Введите только токен веб-сессии, без пробелов и переносов строк.",
        ),
      );
    }
    try {
      await _repo.loginWithToken(t);
      return const SessionState(status: SessionStatus.signedIn);
    } catch (e) {
      return SessionState(
        status: SessionStatus.signedOut,
        error: _humanError(e, uiText("Не удалось войти. Проверьте токен.")),
      );
    }
  });

  String _humanError(Object e, String fallback) {
    if (e is MobileAccountAlreadySaved) {
      return uiText(
        "Этот профиль уже есть в MAXIM. Чтобы добавить второй, выберите его в MAX и подтвердите вход заново.",
      );
    }
    if (e is AccountLimitReached) {
      return uiText(
        "Сохранены два профиля. Чтобы добавить другой, выйдите из одного из них.",
      );
    }
    if (e is InvalidSession) return uiText("Сессия истекла. Войдите снова.");
    if (e is MaxAuthFailure) return e.message;
    if (e is MaxLoginFailed) {
      return uiText("MAX не подтвердил вход. Повторите попытку позже.");
    }
    if (e is WebSocketException) {
      return uiText("Не удалось открыть соединение WebSocket.");
    }
    if (e is SocketException ||
        e is MaxNotConnected ||
        e is MaxTimeout ||
        e is TimeoutException ||
        e is HandshakeException) {
      return uiText(
        "Нет связи с сервером. Проверьте подключение и попробуйте ещё раз.",
      );
    }
    if (e is PlatformException || e is MissingPluginException) {
      return uiText("Защищённое хранилище недоступно. Попробуйте ещё раз.");
    }
    // Исключения платформы и ответы сервера могут содержать личные данные.
    return fallback;
  }

  Future<bool> addAccount() => _select(null);

  Future<bool> switchAccount(int id) => _select(id);

  Future<bool> _select(int? id) async {
    if (_disposed ||
        _closing ||
        _pendingAuth != null ||
        state.status == SessionStatus.loading ||
        state.qrPhase != null ||
        state.authFlow != AuthState.unauthenticated) {
      return false;
    }
    final signedIn = state.status == SessionStatus.signedIn;
    final owner = signedIn ? _repo.client.myProfileId : null;
    if ((signedIn && (owner == null || id == owner)) ||
        (!signedIn && id == null)) {
      return false;
    }

    _closing = true;
    var detached = false;
    try {
      final profiles = await _repo.storage.savedAccounts();
      final expected = await _repo.storage.readMyUserId();
      if (_disposed ||
          signedIn &&
              (owner != expected || owner != _repo.client.myProfileId) ||
          (id == null
              ? profiles.length != 1
              : !profiles.any((p) => p.id == id))) {
        return false;
      }
      // Nothing from the old transport can be delivered to the new profile.
      // Keep its login, encrypted chats and pending outbox intact.
      detached = true;
      await _repo.resetLogin();
      if (_disposed) return false;
      await _repo.storage.selectAccount(id, expected: expected);
      return true;
    } catch (_) {
      return false;
    } finally {
      if (detached && !_disposed) {
        // Also rebuild on a failed write, restoring the last committed owner.
        state = const SessionState(
          status: SessionStatus.loading,
          restartScope: true,
        );
      } else {
        _closing = false;
      }
    }
  }

  Future<void> logout({int? keepDarkPasswordsFor}) =>
      _logout(expired: false, keepDarkPasswordsFor: keepDarkPasswordsFor);

  Future<void> _logout({
    required bool expired,
    int? keepDarkPasswordsFor,
  }) async {
    if (_closing || _disposed) return;
    if (keepDarkPasswordsFor != null &&
        (expired ||
            state.status != SessionStatus.signedIn ||
            keepDarkPasswordsFor <= 0 ||
            _repo.client.myProfileId != keepDarkPasswordsFor)) {
      return;
    }
    _closing = true;
    String? error = expired ? uiText("Сессия истекла. Войдите снова.") : null;
    try {
      final pending = _pendingAuth;
      final attempt = _qr;
      _qr = null;
      await attempt?.cancel();
      if (pending != null) await pending.future;
      await _repo.logout(keepDarkPasswordsFor: keepDarkPasswordsFor);
    } catch (_) {
      error = uiText(
        "Не удалось удалить данные входа. После перезапуска сессия может восстановиться.",
      );
    } finally {
      _closing = false;
    }
    if (!_disposed) {
      ref.invalidate(savedAccountsProvider);
      state = SessionState(status: SessionStatus.signedOut, error: error);
    }
  }
}

final sessionProvider = NotifierProvider<SessionController, SessionState>(
  SessionController.new,
);

final savedAccountsProvider = FutureProvider<List<AccountSummary>>((ref) {
  return ref.watch(secureStorageProvider).savedAccounts();
});
