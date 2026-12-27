import 'dart:io';

import '../../core/errors.dart';
import '../local/secure_storage.dart';
import '../max/max_client.dart';
import '../max/qr_auth.dart';
import 'qr_login_attempt.dart';

enum AuthState { unauthenticated, awaitingSms, awaiting2fa, authenticated }

class AuthRepository {
  AuthRepository({
    required this.client,
    required this.storage,
    this.desktop = false,
  });

  final bool desktop;
  final MaxClient client;
  final SecureStorage storage;

  String? _verifyToken;
  String? _trackId;
  bool get hasSmsChallenge => _verifyToken != null;
  bool get hasPasswordChallenge => _trackId != null;
  // New number sign-ins use the same web session as MAXIM for Windows.
  // Pick once, before the request. Never retry as another session type.
  static const _phoneDeviceType = 'WEB';

  // Only an old login with no stored session kind needs the platform default.
  String get _legacyDeviceType =>
      desktop
          ? 'WEB'
          : Platform.isIOS
          ? 'IOS'
          : 'ANDROID';

  /// Повторяем исходный тип сессии, в том числе для старых токенов.
  /// При временных ошибках ключ остаётся в защищённом хранилище.
  Future<bool> tryRestoreSession() async {
    final saved = await storage.activeLogin();
    if (saved == null) return false;
    final deviceType = switch (saved.kind) {
      'web' => 'WEB',
      'ios' => 'IOS',
      'android' => 'ANDROID',
      _ => _legacyDeviceType,
    };
    try {
      await client.connect(deviceType: deviceType);
      await _completeLogin(
        saved.token,
        deviceType,
        restoring: true,
        expectedProfile: saved.owner,
      );
      return true;
    } on InvalidSession {
      await storage.wipe();
      rethrow;
    }
  }

  Future<void> loginWithToken(String token) async {
    await resetLogin();
    await client.connect(deviceType: 'WEB');
    await _completeLogin(token, 'WEB');
  }

  Future<void> completeQr(QrLoginAttempt attempt, QrResult result) async {
    final token = result.token;
    final id = result.profileId;
    if (token == null ||
        token.isEmpty ||
        id == null ||
        id <= 0 ||
        result.passwordTrack != null) {
      throw const InvalidSession();
    }
    // End the temporary QR connection. The same client keeps the same device
    // ID for the normal mobile WEB session and its subsequent restoration.
    attempt.checkActive();
    await client.close();
    attempt.checkActive();
    await client.connect(deviceType: 'WEB');
    attempt.checkActive();
    await _completeLogin(token, 'WEB', expectedProfile: id, qr: attempt);
  }

  Future<Duration?> requestSms(String phone) async {
    await resetLogin();
    try {
      await client.connect(deviceType: _phoneDeviceType);
      final challenge = await client.startAuthSms(phone);
      _verifyToken = challenge.token;
      return challenge.retryIn;
    } catch (_) {
      // No challenge exists. Drop this connection, leaving saved logins alone.
      await resetLogin();
      rethrow;
    }
  }

  Future<AuthState> submitSmsCode(String code) async {
    final challenge = _verifyToken;
    if (challenge == null) throw StateError('Запросите новый код');
    final reconnect = !client.isConnected;
    if (reconnect) {
      await client.connect(deviceType: _phoneDeviceType);
    }
    // Одноразовый код отправляется только один раз.
    _verifyToken = null;
    final ({String? authToken, String? trackId}) result;
    try {
      result = await client.confirmSms(challenge, code);
    } on MaxAuthFailure catch (e, stack) {
      final diagnostic = e.smsDiagnostic;
      if (diagnostic == null) rethrow;
      Error.throwWithStackTrace(
        MaxAuthFailure(
          e.issue,
          retryIn: e.retryIn,
          smsDiagnostic: diagnostic.withReconnect(reconnect),
        ),
        stack,
      );
    }
    if (result.authToken != null) {
      await _completeLogin(
        result.authToken!,
        _phoneDeviceType,
        fromPhone: true,
      );
      return AuthState.authenticated;
    }
    _trackId = result.trackId;
    return AuthState.awaiting2fa;
  }

  Future<void> submit2fa(String password) async {
    final trackId = _trackId;
    if (trackId == null) throw StateError('Запросите новый код');
    if (!client.isConnected) {
      await client.connect(deviceType: _phoneDeviceType);
    }
    final token = await client.confirm2fa(trackId, password);
    _trackId = null;
    await _completeLogin(token, _phoneDeviceType, fromPhone: true);
  }

  Future<void> resetLogin() async {
    _verifyToken = null;
    _trackId = null;
    await client.close();
  }

  Future<void> logout({int? keepDarkPasswordsFor}) async {
    try {
      await resetLogin();
    } finally {
      await storage.wipe(keepDarkPasswordsFor: keepDarkPasswordsFor);
    }
  }

  Future<void> _completeLogin(
    String token,
    String deviceType, {
    bool restoring = false,
    bool fromPhone = false,
    int? expectedProfile,
    QrLoginAttempt? qr,
  }) async {
    try {
      try {
        if (qr == null) {
          await client.login(token);
        } else {
          await client.loginQr(token, expectedProfile!);
          qr.checkActive();
        }
      } on MaxLoginFailed catch (e) {
        if (!restoring &&
            fromPhone &&
            e is! InvalidSession &&
            e is! MaxAuthFailure) {
          throw const MaxAuthFailure(AuthIssue.loginRejected);
        }
        rethrow;
      }
      final id = client.myProfileId;
      if (id == null || id <= 0) throw const MaxError('Нет профиля');
      // Восстановление прошлой сессии не может менять владельца базы.
      // При явном новом входе смена аккаунта допустима.
      if (expectedProfile != null && id != expectedProfile) {
        throw const InvalidSession();
      }
      qr?.commit();
      await storage.saveAccount(
        id: id,
        token: token,
        kind: deviceType.toLowerCase(),
        name: client.profileName,
        phone: client.maskedPhone,
      );
    } catch (_) {
      await resetLogin();
      rethrow;
    }
  }
}
