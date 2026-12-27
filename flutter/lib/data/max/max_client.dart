import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:logger/logger.dart';
import 'package:uuid/uuid.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/constants.dart';
import '../../core/errors.dart';
import '../../core/sms_diagnostic.dart';
import 'contact_name.dart';
import 'login_chats.dart';
import 'lz4_block.dart';
import 'max_codec.dart';
import 'max_transport.dart';
import 'models/chat_preview.dart' show isServiceOnly;
import 'models/contact.dart' show MaxContact, contactPhone;
import 'models/forward_message.dart';
import 'models/incoming_message.dart';
import 'models/wire_int.dart';
import 'own_stories.dart';
import 'privacy_settings.dart';
import 'qr_auth.dart';
import 'reconnect_policy.dart';

part 'account_blocklist.dart';
part 'account_folders.dart';
part 'account_security.dart';
part 'contact_directory.dart';
part 'device_qr.dart';
part 'incoming_call.dart';
part 'login_contacts.dart';

/// Сервер однозначно отклонил сохранённые данные входа.
class InvalidSession extends MaxLoginFailed {
  const InvalidSession() : super('Сессия истекла');
}

/// A delay limits a new request only. The current code can be entered now.
final class SmsChallenge {
  const SmsChallenge(this.token, {this.retryIn});
  final String token;
  final Duration? retryIn;
}

/// Состояние транспортного соединения. На него подписывается UI и репозитории.
enum MaxConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  loginPaused,
}

enum _QrStep { initializing, ready, waiting, approved, password, consumed }

// A fresh identity for each login. Only the non-secret session type is exposed.
final class _CallSession {
  _CallSession(this.type, Object? contacts)
    : invitations = _IncomingCalls(contacts);
  final _IncomingCalls invitations;
  final String type;
}

/// Один MaxClient = одно соединение с MAX (TLS или WSS) и один читающий
/// сабскрипшен. Запросы идут через [_request], ответы матчатся по seq.
/// Сервер-пуш сваливается в [incomingStream].
class MaxClient {
  MaxClient({
    Logger? logger,
    this.deviceIdLoader,
    this.userAgentLoader,
    Stopwatch? connectionClock,
  }) : _clock = (connectionClock ?? Stopwatch())..start(),
       _log = logger ?? Logger(printer: PrettyPrinter(methodCount: 0)) {
    _reconnect = _ReconnectManager(this, _log);
  }

  final Logger _log;
  late final _ReconnectManager _reconnect;

  /// Источник стабильного deviceId. Вызывается один раз перед первым INIT,
  /// результат кешируется на всё время жизни клиента. Если null (например в
  /// CLI), генерируется разовый UUID — как в python-клиенте.
  final Future<String> Function()? deviceIdLoader;

  /// Источник поля `userAgent` для INIT по текущему deviceType. Если null или
  /// бросает — используется минимальный проверенный набор. См. DeviceProfile.
  final Future<Map<String, Object?>> Function(String deviceType)?
  userAgentLoader;

  /// Вызывается когда сервер отверг сохранённый токен (FAIL_LOGIN_TOKEN) —
  /// UI должен разлогинить и показать экран входа, а не висеть в reconnect.
  void Function()? _authInvalid;
  set onAuthInvalid(void Function()? cb) => _authInvalid = cb;

  String? _token;

  /// Measure from the last login request even if the reply was lost.
  final Stopwatch _clock;
  Duration? _lastLogin;
  Duration get sinceLastLogin =>
      _lastLogin == null
          ? const Duration(days: 3650)
          : _clock.elapsed - _lastLogin!;

  // Как в настольной версии, PING отделён от запросов профиля.
  Timer? _keepalive;
  Timer? _idleProbe;
  bool _foreground = true;
  bool _networkAvailable = true;
  int _probeGeneration = 0;
  int? _activeProbe;
  bool get _canReconnect => _foreground && _networkAvailable;
  int _received = 0;
  int _pingReplies = 0;
  int _dropCount = 0;
  int _loginCount = 0;
  String? _lastDrop;
  String? _retryError;
  int get retryInSeconds => _reconnect.remaining;
  int get reconnectCount => _dropCount;
  int get loginCount => _loginCount;
  int get pingReplies => _pingReplies;
  String? get lastDisconnectReason => _retryError ?? _lastDrop;
  // Only the isolated QR receiver needs WSS in production. Opening a
  // mobile WEB session, including after QR approval, still uses TLS.
  _QrStep? _qrStep;
  String? _qrTrack;
  Duration? _qrDeadline;
  bool _webLoginReady = false;
  bool get _useWss =>
      _deviceType == 'WEB' &&
      (_qrStep != null || const bool.fromEnvironment('MAXIM_TEST_WSS'));
  String get transportName => _useWss ? 'WSS' : 'TLS';

  void retryConnection() {
    if (_closed || _token == null || !_canReconnect) return;
    if (currentState == MaxConnectionState.loginPaused) {
      // Only an explicit UI action can resume a server-rejected login.
      _emitState(MaxConnectionState.reconnecting);
      _reconnect.start();
    }
    if (currentState == MaxConnectionState.reconnecting) {
      _reconnect.retrySooner();
    }
  }

  void setForeground(bool active) {
    if (_foreground == active) return;
    _foreground = active;
    ++_probeGeneration;
    if (_closed) return;
    if (!_canReconnect) {
      _reconnect.pause();
      return;
    }
    _resumeLink();
  }

  /// A changed default route does not prove the old socket is dead.
  /// Recheck it first, keeping in-flight sends on their original session.
  void networkChanged({required bool available}) {
    _networkAvailable = available;
    if (_closed) return;
    if (!_canReconnect) {
      ++_probeGeneration;
      _reconnect.pause();
      return;
    }
    _resumeLink();
  }

  void _resumeLink() {
    if (currentState == MaxConnectionState.reconnecting) {
      retryConnection();
    } else {
      if (_activeProbe == _probeGeneration) return;
      checkConnection();
      // WebSocket has its own protocol-level ping/pong. On raw TLS a
      // read-only probe after resume distinguishes an idle link from a dead one.
      if (!_useWss &&
          _socket != null &&
          _token != null &&
          currentState == MaxConnectionState.connected) {
        unawaited(_confirmLink(_socket!));
      }
    }
  }

  Future<void> _confirmLink(MaxTransport s) async {
    if (!_canReconnect || _activeProbe == _probeGeneration) return;
    final generation = ++_probeGeneration;
    _activeProbe = generation;
    try {
      await _probeLink(s, generation);
    } finally {
      if (_activeProbe == generation) _activeProbe = null;
    }
  }

  Future<void> _probeLink(MaxTransport s, int generation) async {
    final before = _received;
    // A single slow response on mobile data is not proof the link is dead.
    // This retry is limited to a read-only probe, never a send or login.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _request(
          MaxOp.profile,
          const {},
          timeout: const Duration(seconds: 15),
        );
        return;
      } on MaxTimeout {
        if (generation != _probeGeneration ||
            !_canReconnect ||
            !identical(s, _socket) ||
            before != _received ||
            currentState != MaxConnectionState.connected) {
          return;
        }
      } catch (_) {
        // A closed socket, logout or received error has its own outcome.
        return;
      }
    }
    _handleDrop('Нет ответа от MAX');
  }

  static const _pingInterval = Duration(seconds: 20);
  static const _pingOp = 1;
  static const _logoutOp = 20;
  static const _messageOp = 128;

  String get deviceId => _deviceId ?? '(unresolved)';

  /// Кеш разрешённого deviceId. null до первого [_resolveDeviceId].
  String? _deviceId;

  /// Разрешить deviceId один раз: сперва из loader (persisted), при его
  /// отсутствии — разовый UUID. Повторные вызовы возвращают тот же id, чтобы
  /// reconnect не менял идентичность устройства внутри одной сессии.
  Future<String> _resolveDeviceId() async {
    final cached = _deviceId;
    if (cached != null) return cached;
    final loaded = await deviceIdLoader?.call().timeout(
      const Duration(seconds: 10),
    );
    final resolved =
        (loaded != null && loaded.isNotEmpty) ? loaded : const Uuid().v4();
    _deviceId = resolved;
    return resolved;
  }

  MaxTransport? _socket;
  Future<void>? _writeTail;
  StreamSubscription<Uint8List>? _sub;
  int _seq = 0;
  int _epoch = 0;
  bool _closed = false;
  final _pending = <int, ({int opcode, Completer<MaxFrame> result})>{};
  // LOGIN и следующие уведомления могут прийти в одном чтении TLS.
  // До проверки владельца их нельзя передавать в открытый чат.
  List<MaxFrame>? _afterLogin;
  final _pushCtrl = StreamController<IncomingMessage>.broadcast();
  final _uploadReady =
      StreamController<({String field, int id, bool success})>.broadcast();
  Stream<({int audioId, bool success})> get audioReady => _uploadReady.stream
      .where((event) => event.field == 'audioId')
      .map((event) => (audioId: event.id, success: event.success));

  /// op 136 identifies the attachment by both field and value. The same
  /// numeric ID may belong to a different file, video or voice recording.
  Stream<bool> uploadReady(String field, int id) => _uploadReady.stream
      .where((event) => event.field == field && event.id == id)
      .map((event) => event.success);

  int get connectionEpoch => _epoch;
  final _stateCtrl = StreamController<MaxConnectionState>.broadcast();
  MaxConnectionState _state = MaxConnectionState.disconnected;
  final _bufferBuilder = BytesBuilder(copy: false);

  Stream<IncomingMessage> get incomingStream => _pushCtrl.stream;
  Stream<MaxConnectionState> get connectionState => _stateCtrl.stream;
  MaxConnectionState get currentState => _state;
  String? get token => _token;
  bool get isConnected => _socket != null && !_closed;
  bool get canPrefetchHistory => _canReconnect && callSession != null;

  void _emitState(MaxConnectionState s) {
    if (_state == s) return;
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  /// Тип устройства при выдаче токена: ANDROID, IOS или WEB.
  String _deviceType = MaxProto.deviceType;

  Future<MaxTransport> openSocket() => MaxTransport.connect(web: _useWss);

  /// [deviceType] null => сохранить текущий (важно для reconnect: иначе
  /// переподключение сбрасывало бы WEB-сессию на ANDROID и сервер отвергал
  /// бы веб-токен с login.cred).
  Future<void> connect({String? deviceType}) => _connect(deviceType);

  /// Never replace an active session or a login already in progress.
  Future<void> connectQr() async {
    if (_token != null ||
        _socket != null ||
        _state != MaxConnectionState.disconnected) {
      throw const MaxLoginFailed('Для входа по QR нужно отдельное соединение.');
    }
    await _connect('WEB', forQr: true);
  }

  Future<void> _connect(String? deviceType, {bool forQr = false}) async {
    if (_socket != null) await _disconnect();
    if (deviceType != null) _deviceType = deviceType;
    _qrStep = forQr ? _QrStep.initializing : null;
    final epoch = ++_epoch;
    _closed = false;
    _emitState(
      _token == null
          ? MaxConnectionState.connecting
          : MaxConnectionState.reconnecting,
    );
    try {
      final s = await openSocket();
      if (_closed || epoch != _epoch) {
        s.destroy();
        throw const MaxNotConnected('closed');
      }
      _socket = s;
      _seq = 0;
      bool current() => !_closed && epoch == _epoch && identical(s, _socket);
      _sub = s.input.listen(
        (chunk) {
          if (!current()) return;
          _received++;
          _onData(chunk);
        },
        onError: (Object error) {
          if (current()) _handleDrop('Ошибка чтения сети');
        },
        onDone: () {
          if (current()) _handleDrop('Соединение закрыто');
        },
        cancelOnError: true,
      );
      final deviceId = await _resolveDeviceId();
      final userAgent = await _resolveUserAgent();
      _checkSocket(s);
      final init = await _request(MaxOp.init, {
        'userAgent': userAgent,
        'deviceId': deviceId,
      });
      _checkSocket(s);
      if (forQr) {
        if (init.body.isNotEmpty) {
          _authReply(init, AuthIssue.loginRejected, AuthIssue.loginRejected);
        }
        _qrStep = _QrStep.ready;
      } else if (_deviceType == 'WEB' && _token == null) {
        _webLoginReady = true;
      }
      // До успешного LOGIN не разрешаем дренировать очередь сообщений.
    } catch (_) {
      if (epoch == _epoch) {
        await _disconnect();
        _emitState(
          _token == null
              ? MaxConnectionState.disconnected
              : MaxConnectionState.reconnecting,
        );
      }
      rethrow;
    }
  }

  void _checkSocket(MaxTransport? socket) {
    if (!isConnected || socket != _socket) {
      throw const MaxNotConnected('disconnected');
    }
  }

  Future<void> reconnect() async {
    final token = _token;
    if (token == null || _closed) throw const MaxNotConnected('closed');
    await _disconnect();
    if (_closed || _token != token) throw const MaxNotConnected('closed');
    await connect();
    if (!_canReconnect || _closed || _token != token) {
      throw const MaxNotConnected('reconnect paused');
    }
    await login(token);
  }

  Future<void> _disconnect() async {
    _qrStep = null;
    _qrTrack = null;
    _qrDeadline = null;
    _webLoginReady = false;
    _afterLogin = null;
    _resetCalls();
    _resetPrivacy();
    _stopKeepalive();
    final sub = _sub;
    _sub = null;
    _socket?.destroy();
    _socket = null;
    _writeTail = null;
    _bufferBuilder.clear();
    _failAllPending(const MaxNotConnected('disconnected'));
    try {
      await sub?.cancel().timeout(const Duration(seconds: 2));
    } catch (_) {
      // The old transport was destroyed and its listeners are detached.
    }
  }

  Future<void> close() async {
    _closed = true;
    ++_epoch;
    _reconnect.cancel();
    _token = null;
    _lastSyncedChats = null;
    _loginContacts[this]?._close();
    _loginContacts[this] = null;
    _myProfileId = null;
    _maskedPhone = null;
    _profileName = null;
    _lastDrop = null;
    _retryError = null;
    _dropCount = _pingReplies = _loginCount = 0;
    _lastLogin = null;
    _emitState(MaxConnectionState.disconnected);
    await _disconnect();
  }

  /// Минимальный userAgent — проверен рабочим python-клиентом, используется
  /// как fallback и для WEB.
  Map<String, Object?> _minimalUserAgent() => {
    'deviceType': _deviceType,
    'locale': MaxProto.locale,
    'appVersion': MaxProto.appVersion,
  };

  Future<Map<String, Object?>> _resolveUserAgent() async {
    final loader = userAgentLoader;
    if (loader == null) return _minimalUserAgent();
    try {
      final ua = await loader(_deviceType).timeout(const Duration(seconds: 5));
      if (ua.isEmpty) return _minimalUserAgent();
      return ua;
    } catch (_) {
      _log.w('Device details unavailable');
      return _minimalUserAgent();
    }
  }

  // ─────────────────────────── auth ───────────────────────────

  // Read named fields only. In raw MessagePack even a length byte can look
  // like part of a token. A longer string may belong to an unrelated field.
  static String _authValue(
    Object? value,
    AuthIssue issue, {
    int limit = 65536,
    Duration? retryIn,
  }) {
    if (value is! String ||
        value.isEmpty ||
        value.length > limit ||
        RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(value)) {
      throw MaxAuthFailure(issue, retryIn: retryIn);
    }
    return value;
  }

  // An explicit refusal (cmd=3) always wins. An empty error marker on a
  // success frame is not proof of login. Its payload still has to pass
  // the stage-specific checks, then LOGIN must return a valid profile.
  static bool _hasAuthError(Object? value) =>
      value != null && value != false && value != 0 && value != '';

  static String? _authErrorKey(Object? value) {
    if (value is Map) value = value['code'];
    if (value is int && value == 429) return '429';
    if (value is! String || value.length > 64) return null;
    return value.trim().toLowerCase().replaceAll(RegExp(r'[_\s-]+'), '.');
  }

  // A setup prompt belongs on the already signed-in phone. It is distinct
  // from the password challenge that continues this sign-in.
  static const _setupPrompts = {
    'установите пароль для входа',
    'необходимо установить пароль для входа',
    'для входа необходимо установить пароль',
    'требуется установить пароль для входа',
    'требуется установить 2fa',
    'логин ограничен. требуется установить 2fa',
    'вход ограничен. требуется установить 2fa',
    'set a sign-in password',
    'password setup required',
    '2fa setup required',
  };

  // Only used for a refused request with no recognized machine code.
  // Match whole sentences only. No interpolation, storage or logging of
  // server text, and no new network action based on a message.
  static AuthIssue? _requestExplanation(Map data) {
    final reasons = <AuthIssue>{};
    for (final source in [data, data['error']]) {
      if (source is! Map) continue;
      for (final name in ['localizedMessage', 'message']) {
        final raw = source[name];
        if (raw is! String || raw.length > 256) continue;
        final text = raw
            .trim()
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), ' ')
            .replaceFirst(RegExp(r'[.!]$'), '');
        final reason = switch (text) {
          'слишком много попыток' ||
          'слишком много запросов' ||
          'превышен лимит попыток' ||
          'слишком много попыток. попробуйте позже' ||
          'слишком много запросов. попробуйте позже' ||
          'too many attempts' ||
          'too many requests' => AuthIssue.rateLimited,
          'неверный формат номера телефона' ||
          'некорректный номер телефона' ||
          'invalid phone number' => AuthIssue.requestPhone,
          'требуется дополнительная проверка' ||
          'additional verification required' => AuthIssue.requestCheck,
          _ when _setupPrompts.contains(text) => AuthIssue.requestPassword,
          'sign-in password required' => AuthIssue.requestPassword,
          'обновите приложение' ||
          'необходимо обновить приложение' ||
          'app update required' => AuthIssue.requestUpdate,
          _ => null,
        };
        if (reason != null) reasons.add(reason);
      }
    }
    return reasons.length == 1 ? reasons.single : null;
  }

  // Only after a matched negative reply to code confirmation. Never use
  // arbitrary response text as a UI message or as a reason to retry.
  static AuthIssue? _confirmationExplanation(Map data) {
    final reasons = <AuthIssue>{};
    for (final part in [data, data['error'], data['errorData']]) {
      if (part is! Map) continue;
      for (final field in ['localizedMessage', 'message']) {
        final raw = part[field];
        if (raw is! String || raw.length > 256) continue;
        final message = raw
            .trim()
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), ' ')
            .replaceFirst(RegExp(r'[.!]$'), '');
        final issue = switch (message) {
          _ when _setupPrompts.contains(message) => AuthIssue.codeSetupRequired,
          'неверный код' ||
          'неверный код подтверждения' ||
          'код введён неверно' ||
          'код введен неверно' ||
          'incorrect verification code' ||
          'invalid verification code' => AuthIssue.codeIncorrect,
          'срок действия кода истёк' ||
          'срок действия кода истек' ||
          'код подтверждения устарел' ||
          'verification code expired' => AuthIssue.codeExpired,
          'слишком много попыток' ||
          'too many attempts' => AuthIssue.rateLimited,
          _ => null,
        };
        if (issue != null) reasons.add(issue);
      }
    }
    return reasons.length == 1 ? reasons.single : null;
  }

  // Never use an SMS expiry, a verification code or a number embedded in a
  // message as a delay. Nested error details apply only to rejected requests.
  static Duration? _requestWait(Map data, {required bool rejected}) {
    var seconds = 0;
    for (final part in [
      data,
      if (rejected) data['error'],
      if (rejected) data['errorData'],
    ]) {
      if (part is! Map) continue;
      for (final field in ['retryAfterSeconds', 'blockingDuration']) {
        final value = part[field];
        if (value is int && value > seconds && value <= 86400) {
          seconds = value;
        }
      }
    }
    return seconds == 0 ? null : Duration(seconds: seconds);
  }

  static AuthIssue _requestIssue(MaxFrame frame, Set<String?> keys) {
    if (keys.any(
      const {
        'phone.invalid',
        'invalid.phone',
        'phone.number.invalid',
        'invalid.phone.number',
        'phone.format.invalid',
      }.contains,
    )) {
      return AuthIssue.requestPhone;
    }
    if (keys.any(
      const {
        'captcha.required',
        'verification.required',
        'challenge.required',
      }.contains,
    )) {
      return AuthIssue.requestCheck;
    }
    if (frame.cmd == 1) return AuthIssue.requestConflict;
    // This response belongs to the code request. It says nothing about
    // delivery, the account password or the ability to restore an old login.
    final refusal = frame.decoded;
    if (refusal is Map) {
      for (final part in [refusal, refusal['error'], refusal['errorData']]) {
        if (part is! Map) continue;
        for (final name in ['error', 'errorCode', 'code', 'reason', 'type']) {
          if (name == 'type' && identical(part, refusal)) continue;
          if (_authErrorKey(part[name]) == 'client.unsupported.version') {
            return AuthIssue.requestUpdate;
          }
        }
      }
    }
    if (keys.contains('password.required') ||
        keys.contains('password.setup.required')) {
      return AuthIssue.requestPassword;
    }
    if (keys.contains('app.update.required') ||
        keys.contains('app.version.outdated')) {
      return AuthIssue.requestUpdate;
    }
    if (frame.body.isNotEmpty && frame.decoded is! Map) {
      return AuthIssue.requestUnreadable;
    }
    final body = frame.decoded;
    if (body is Map) {
      final reason = _requestExplanation(body);
      if (reason != null) return reason;
    }
    final hasMarker =
        body is Map &&
        ['error', 'errorCode', 'code'].any((key) => _hasAuthError(body[key]));
    return hasMarker ? AuthIssue.requestRejected : AuthIssue.requestNoReason;
  }

  static Map _authReply(
    MaxFrame frame,
    AuthIssue rejected,
    AuthIssue incomplete,
  ) {
    final data = frame.decoded;
    final error = data is Map ? data['error'] : null;
    final errorCode = data is Map ? data['errorCode'] : null;
    final hasError = _hasAuthError(error) || _hasAuthError(errorCode);
    if (frame.cmd != 1 || hasError) {
      // Only known error categories can be shown. No arbitrary server text.
      final keys = {_authErrorKey(error), _authErrorKey(errorCode)};
      Duration? wait;
      final requesting = rejected == AuthIssue.requestRejected;
      final refusedCode = rejected == AuthIssue.codeRejected && frame.cmd == 3;
      // A contradictory reply must still preserve a server wait. Never use
      // message text from a success envelope to classify a wrong code.
      if (rejected == AuthIssue.codeRejected &&
          frame.cmd == 1 &&
          hasError &&
          data is Map) {
        wait = _requestWait(data, rejected: true);
      }
      SmsDiagnostic? detailsForRefusal({bool onlyWithHints = false}) {
        if (!inspectSmsRefusals || frame.cmd != 3 || data is! Map) return null;
        final diagnostic = SmsDiagnostic.fromRefusal(data);
        return onlyWithHints && !diagnostic.hasHints ? null : diagnostic;
      }

      if ((requesting || refusedCode) && data is Map) {
        // A success envelope containing an explicit error can still have
        // a retry limit. Keep the error category and respect that limit.
        wait = _requestWait(data, rejected: true);
        // A standalone code can also describe a successful response. It may
        // qualify an existing refusal but must never trigger one by itself.
        keys.add(_authErrorKey(data['code']));
        if (error is Map) {
          keys.add(_authErrorKey(error['errorCode']));
          keys.add(_authErrorKey(error['type']));
        }
        if (frame.cmd == 3) {
          keys.add(_authErrorKey(data['reason']));
          if (error is Map) keys.add(_authErrorKey(error['reason']));
          final details = data['errorData'];
          if (details is Map) {
            for (final field in [
              'reason',
              'error',
              'code',
              'errorCode',
              'type',
            ]) {
              keys.add(_authErrorKey(details[field]));
            }
          }
        }
      }
      if (requesting && data is Map) {
        // The same symbolic status may be qualified by the operation.
        for (final key in keys.whereType<String>().toList()) {
          for (final prefix in const [
            'verify.request.',
            'auth.request.',
            'verify.',
            'auth.',
            'sms.',
          ]) {
            if (key.startsWith(prefix)) keys.add(key.substring(prefix.length));
          }
        }
      }
      if (keys.any(
        const {
          'too.many.requests',
          'too.many.attempts',
          'rate.limit',
          'rate.limited',
          'limit.exceeded',
          'flood.wait',
          '429',
          'too.many.sms',
          'sms.rate.limit',
          'sms.rate.limited',
          'sms.limit.exceeded',
        }.contains,
      )) {
        throw MaxAuthFailure(AuthIssue.rateLimited, retryIn: wait);
      }
      if (rejected == AuthIssue.requestRejected) {
        final issue = _requestIssue(frame, keys);
        // A waiting period must not hide a specific response such as a
        // required check. Keep the same cooldown either way.
        if (frame.cmd == 3 &&
            wait != null &&
            (issue == AuthIssue.requestRejected ||
                issue == AuthIssue.requestNoReason)) {
          throw MaxAuthFailure(AuthIssue.rateLimited, retryIn: wait);
        }
        throw MaxAuthFailure(
          issue,
          retryIn: wait,
          smsDiagnostic: switch (issue) {
            AuthIssue.requestRejected => detailsForRefusal(),
            AuthIssue.requestNoReason => detailsForRefusal(onlyWithHints: true),
            _ => null,
          },
        );
      }
      if (rejected == AuthIssue.codeRejected) {
        MaxAuthFailure refusal(AuthIssue issue) =>
            MaxAuthFailure(issue, retryIn: wait);
        if (keys.any(
          const {
            'code.expired',
            'verify.code.expired',
            'sms.code.expired',
            'auth.code.expired',
          }.contains,
        )) {
          throw refusal(AuthIssue.codeExpired);
        }
        if (keys.any(
          const {
            'code.invalid',
            'verify.code.invalid',
            'sms.code.invalid',
            'auth.code.invalid',
            'code.incorrect',
            'verify.code.incorrect',
            'auth.code.incorrect',
            'sms.code.incorrect',
            'incorrect.code',
            'invalid.code',
            'code.wrong',
            'wrong.code',
            'verify.code.wrong',
          }.contains,
        )) {
          throw refusal(AuthIssue.codeIncorrect);
        }
        if (keys.contains('login.cred')) {
          throw refusal(AuthIssue.codeCredentials);
        }
        if (keys.contains('auth.token.expired') ||
            keys.contains('verify.token.expired')) {
          throw refusal(AuthIssue.codeRequestExpired);
        }
        if (frame.cmd == 1) {
          throw refusal(AuthIssue.codeConflict);
        }
        if (refusedCode && data is Map) {
          if (keys.contains('password.setup.required')) {
            throw refusal(AuthIssue.codeSetupRequired);
          }
          if (keys.contains('password.required')) {
            throw refusal(AuthIssue.requestPassword);
          }
          final reason = _confirmationExplanation(data);
          if (reason != null) throw refusal(reason);
          if (hasError ||
              _hasAuthError(data['code']) ||
              _hasAuthError(data['reason']) ||
              data['errorData'] is Map) {
            throw MaxAuthFailure(
              AuthIssue.codeRejected,
              retryIn: wait,
              smsDiagnostic: detailsForRefusal(),
            );
          }
        }
        if (!hasError) {
          throw MaxAuthFailure(
            AuthIssue.codeNoReason,
            retryIn: wait,
            smsDiagnostic: detailsForRefusal(onlyWithHints: true),
          );
        }
      }
      throw MaxAuthFailure(rejected, retryIn: wait);
    }
    if (data is! Map) throw MaxAuthFailure(incomplete);
    return data;
  }

  static String _loginValue(Map data, AuthIssue incomplete) {
    final attrs = data['tokenAttrs'];
    if (attrs is! Map || data.containsKey('passwordChallenge')) {
      throw MaxAuthFailure(incomplete);
    }
    final login = attrs['LOGIN'];
    if (login is! Map) {
      if (!attrs.containsKey('LOGIN') && attrs['REGISTER'] is Map) {
        throw const MaxAuthFailure(AuthIssue.registrationRequired);
      }
      throw MaxAuthFailure(incomplete);
    }
    return _authValue(login['token'], incomplete);
  }

  Future<SmsChallenge> startAuthSms(String phone) async {
    final f = await _request(MaxOp.authRequest, {
      'phone': phone,
      'type': 'START_AUTH',
      // Send the selected language. Leave identity and delivery channel untouched.
      'language': uiLanguage,
    });
    final data = _authReply(
      f,
      AuthIssue.requestRejected,
      AuthIssue.requestIncomplete,
    );
    final wait = _requestWait(data, rejected: false);
    return SmsChallenge(
      _authValue(data['token'], AuthIssue.requestIncomplete, retryIn: wait),
      retryIn: wait,
    );
  }

  Future<({String? authToken, String? trackId})> confirmSms(
    String verifyToken,
    String code,
  ) async {
    final f = await _request(MaxOp.authConfirm, {
      'token': verifyToken,
      'verifyCode': code,
      'authTokenType': 'CHECK_CODE',
    });
    final data = _authReply(
      f,
      AuthIssue.codeRejected,
      AuthIssue.codeIncomplete,
    );
    if (data.containsKey('passwordChallenge')) {
      final challenge = data['passwordChallenge'];
      if (challenge is! Map) {
        throw const MaxAuthFailure(AuthIssue.passwordIncomplete);
      }
      final trackId = _authValue(
        challenge['trackId'],
        AuthIssue.passwordIncomplete,
        limit: 4096,
      );
      return (authToken: null, trackId: trackId);
    }
    return (
      authToken: _loginValue(data, AuthIssue.codeIncomplete),
      trackId: null,
    );
  }

  Future<String> confirm2fa(String trackId, String password) async {
    final f = await _request(MaxOp.twoFa, {
      'trackId': trackId,
      'password': password,
    });
    final data = _authReply(
      f,
      AuthIssue.passwordRejected,
      AuthIssue.passwordResultIncomplete,
    );
    return _loginValue(data, AuthIssue.passwordResultIncomplete);
  }

  // Consume the current step before writing. Only a complete reply on
  // this same socket may enable another command. Never replay a password
  // or an approval when the outcome of a write is unknown.
  Future<T> _qrRequest<T>(
    _QrStep step,
    int opcode,
    String? trackId,
    T Function(Map) decode, {
    String? password,
  }) async {
    final socket = _socket;
    if (!isConnected ||
        _deviceType != 'WEB' ||
        _token != null ||
        _qrStep != step ||
        _qrTrack != trackId ||
        (step == _QrStep.waiting && _clock.elapsed >= _qrDeadline!)) {
      throw const MaxLoginFailed('Запрос входа по QR-коду недействителен.');
    }
    _qrStep = _QrStep.consumed;
    _qrTrack = null;
    _qrDeadline = null;
    final frame = await _request(
      opcode,
      trackId == null
          ? null // QR_GET has a zero-byte body, even an empty map is wrong.
          : {'trackId': trackId, if (password != null) 'password': password},
      forQr: true,
    );
    _checkSocket(socket);
    return decode(
      _authReply(
        frame,
        password == null ? AuthIssue.loginRejected : AuthIssue.passwordRejected,
        password == null
            ? AuthIssue.loginRejected
            : AuthIssue.passwordResultIncomplete,
      ),
    );
  }

  Future<QrChallenge> createQr() =>
      _qrRequest(_QrStep.ready, MaxOp.qrGet, null, (data) {
        final challenge = QrChallenge.fromResponse(data);
        _qrStep = _QrStep.waiting;
        _qrTrack = challenge.trackId;
        _qrDeadline = _clock.elapsed + challenge.ttl;
        return challenge;
      });

  Future<QrStatus> pollQr(String trackId) =>
      _qrRequest(_QrStep.waiting, MaxOp.qrStatus, trackId, (data) {
        final status = QrStatus.fromResponse(data);
        if (status.available) {
          _qrStep = _QrStep.approved;
          _qrTrack = trackId;
        } else if (status.ttl > Duration.zero) {
          _qrStep = _QrStep.waiting;
          _qrTrack = trackId;
          _qrDeadline = _clock.elapsed + status.ttl;
        }
        return status;
      });

  Future<QrResult> finishQr(String trackId) =>
      _qrRequest(_QrStep.approved, MaxOp.qrLogin, trackId, (data) {
        final result = QrResult.fromResponse(data, allowPassword: true);
        if (result.passwordTrack != null) {
          _qrStep = _QrStep.password;
          _qrTrack = result.passwordTrack;
        }
        return result;
      });

  Future<QrResult> confirmQrPassword(String trackId, String password) async {
    if (password.isEmpty || password.length > 4096) {
      throw const MaxAuthFailure(AuthIssue.passwordRejected);
    }
    return _qrRequest(
      _QrStep.password,
      MaxOp.twoFa,
      trackId,
      (data) => QrResult.fromResponse(data, allowPassword: false),
      password: password,
    );
  }

  /// Логин по сохранённому токену. Возвращает raw payload, оттуда вызывающий
  /// код может вытащить контакты/чаты при синхронизации.
  final _syncedChats = StreamController<List<dynamic>>.broadcast();

  /// Чаты из ответа LOGIN (op 19) вместе с их lastMessage. Нужны, чтобы
  /// восстановить входящие сообщения/медиа, если живой push (op 128) был
  /// пропущен на обрыве: на каждом reconnect LOGIN отдаёт свежий lastMessage.
  Stream<List<dynamic>> get syncedChatsStream => _syncedChats.stream;

  /// Кеш чатов последнего LOGIN — на случай гонки: LOGIN при восстановлении
  /// сессии может прислать чаты ДО того, как репозиторий подпишется на
  /// [syncedChatsStream] (broadcast роняет события без слушателя). Подписчик
  /// дотягивает их через этот геттер в start().
  List<dynamic>? _lastSyncedChats;
  final _usedLoginAnchors = <int>{};
  List<dynamic>? get lastSyncedChats => _lastSyncedChats;

  /// id профиля из ответа LOGIN (op19 profile.contact.id) — это «я». Нужен,
  /// пока storage.myUserId ещё не записан (профиль грузится асинхронно после
  /// логина): иначе при разборе диалога себя не исключить из participants и
  /// именем чата становится собственное имя.
  int? _myProfileId;
  int? get myProfileId => _myProfileId;
  String? _maskedPhone;
  String? get maskedPhone => _maskedPhone;
  String? _profileName;
  String? get profileName => _profileName;

  // Only an authenticated mobile session can approve another device.
  // The WEB receiver and the mobile approver have separate state machines.
  bool get canApproveDeviceQr =>
      const {'ANDROID', 'IOS'}.contains(callSessionLabel(callSession));
  bool _approvingDeviceQr = false;

  Future<void> approveDeviceQr(
    DeviceQrCode code, {
    required Object login,
    required int owner,
    required bool Function() canSend,
  }) => _approveDeviceQr(this, code, login, owner, canSend);

  Future<Uint8List> login(String token) => _login(token);

  /// Verify the approved identity before publishing any session or chats.
  Future<Uint8List> loginQr(String token, int expectedProfile) async {
    if (!_webLoginReady || expectedProfile <= 0) {
      throw const MaxAuthFailure(AuthIssue.loginRejected);
    }
    return _login(
      _authValue(token, AuthIssue.loginRejected),
      expectedProfile: expectedProfile,
    );
  }

  Future<Uint8List> _login(String token, {int? expectedProfile}) async {
    if (_qrStep != null) {
      throw const MaxLoginFailed('Завершите вход по QR-коду.');
    }
    _webLoginReady = false;
    _afterLogin = null;
    _resetCalls();
    _resetPrivacy();
    final socket = _socket;
    _checkSocket(socket);
    _lastLogin = _clock.elapsed;
    _loginCount++;
    _reconnect.noteLogin();
    final f = await _request(MaxOp.login, {
      'token': token,
      'interactive': false,
      'chatsCount': 40,
      'chatsSync': 0,
      'contactsSync': 0,
      'presenceSync': 0,
      'draftsSync': 0,
    });
    _checkSocket(socket);
    final dec = f.decoded;
    Map? profile;
    if (expectedProfile != null) {
      final data = _authReply(
        f,
        AuthIssue.loginRejected,
        AuthIssue.loginRejected,
      );
      final owner = data['profile'];
      final contact = owner is Map ? owner['contact'] : null;
      if (contact is! Map || contact['id'] is! int) {
        throw const InvalidSession();
      }
      profile = contact;
    } else {
      // Для старых сессий сохраняем запрос профиля при неполном LOGIN.
      profile = _owner(dec is Map ? dec['profile'] : null);
      if (_profileId(profile) == null) {
        profile = _owner(await currentProfile());
      }
    }
    final id = _profileId(profile);
    _checkSocket(socket);
    if (id == null || id <= 0) {
      throw const MaxError('Не удалось подтвердить профиль');
    }
    if ((_myProfileId != null && _myProfileId != id) ||
        (expectedProfile != null && expectedProfile != id)) {
      throw const InvalidSession();
    }
    _myProfileId = id;
    _maskedPhone = _phoneMask(profile?['phone']) ?? _maskedPhone;
    if (profile != null) {
      _profileName = displayContactName(
        profile.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
    _token = token;
    _privacyOwner = id;
    if (dec is Map &&
        dec.containsKey('config') &&
        dec['success'] != false &&
        dec['ok'] != false &&
        !_hasAuthError(dec['error']) &&
        !_hasAuthError(dec['errorCode'])) {
      _mergePrivacyConfig(dec['config']);
    }
    // Bind calls to this verified login, preserving the original device type.
    if (const {'WEB', 'ANDROID', 'IOS'}.contains(_deviceType)) {
      _callSession = _CallSession(
        _deviceType,
        _deviceType == 'WEB' && dec is Map ? dec['contacts'] : null,
      );
      _mergeCallConfig(dec is Map ? dec['config'] : null);
    }
    _lastLogin = _clock.elapsed;
    _startKeepalive();
    _reconnect.rearm();
    _retryError = null;
    final rows = dec is Map ? dec['chats'] : null;
    final chats =
        rows is List && dec is Map
            ? withDialogProfiles(rows, dec['contacts'], id)
            : null;
    _lastSyncedChats = chats;
    _usedLoginAnchors.clear();
    if (chats != null && _syncedChats.hasListener) _syncedChats.add(chats);
    final verifiedContacts =
        f.cmd == 1 &&
        dec is Map &&
        _profileId(_owner(dec['profile'])) == id &&
        dec['success'] != false &&
        dec['ok'] != false &&
        !_hasAuthError(dec['error']) &&
        !_hasAuthError(dec['errorCode']);
    loginContacts._replace(id, verifiedContacts ? dec['contacts'] : null);
    _emitState(MaxConnectionState.connected);
    final queued = _afterLogin;
    _afterLogin = null;
    if (queued != null && socket != null) {
      for (final frame in queued) {
        _checkSocket(socket);
        _dispatchPush(socket, frame);
      }
    }
    return f.body;
  }

  static Map? _owner(Object? value) {
    if (value is! Map) return null;
    final profile = value['profile'] is Map ? value['profile'] as Map : value;
    final contact = profile['contact'];
    return contact is Map ? contact : profile;
  }

  static int? _profileId(Map? profile) {
    final id = profile?['id'];
    return id is int ? id : (id is String ? int.tryParse(id) : null);
  }

  static String? _phoneMask(Object? phone) {
    if (phone is! String && phone is! int) return null;
    final digits = phone.toString().replaceAll(RegExp(r'[\s()+-]'), '');
    if (!RegExp(r'^\d{7,15}$').hasMatch(digits)) return null;
    return '•••• ${digits.substring(digits.length - 4)}';
  }

  // Привязка к одному подтверждённому входу. Даже повторный вход
  // в тот же профиль не может завершить запрос, начатый в старой сессии.
  final _callOffers = StreamController<IncomingCallNotice>.broadcast();
  Stream<IncomingCallNotice> get incomingCalls => _callOffers.stream;
  _CallSession? _callSession;
  static String? callSessionLabel(Object? session) =>
      session is _CallSession ? session.type : null;
  Map<String, dynamic>? _callConfig;

  Object? get callSession =>
      isConnected &&
              _state == MaxConnectionState.connected &&
              _myProfileId != null &&
              _token != null
          ? _callSession
          : null;
  Map<String, dynamic>? get callConfig =>
      callSession == null ? null : _callConfig;

  void _resetCalls() {
    _callSession = null;
    _callConfig = null;
  }

  void _mergeCallConfig(Object? raw) {
    if (_callSession == null) return;
    if (raw is! Map) {
      _callConfig = null;
      return;
    }
    final saved = <String, dynamic>{...?_callConfig};
    for (final section in const ['server', 'experiments']) {
      if (!raw.containsKey(section)) continue;
      final source = raw[section];
      if (source is! Map) {
        _callConfig = null;
        return;
      }
      final fields = <String, dynamic>{};
      for (final key in const [
        'p2p-calls-enabled',
        'calls-fast-hangup',
        'calls-endpoint',
        'calls-test-domain',
      ]) {
        if (!source.containsKey(key)) continue;
        if (section == 'experiments' && key != 'p2p-calls-enabled') continue;
        final value = source[key];
        final isString = key == 'calls-endpoint' || key == 'calls-test-domain';
        if (isString
            ? value is! String
            : value is! bool && !(value == null && section == 'experiments')) {
          _callConfig = null;
          return;
        }
        fields[key] = value;
      }
      saved[section] = Map<String, dynamic>.unmodifiable(fields);
    }
    _callConfig = Map<String, dynamic>.unmodifiable(saved);
  }

  void _checkCallSession(Object session) {
    if (!identical(callSession, session)) {
      throw const MaxNotConnected('Соединение с MAX изменилось.');
    }
  }

  // Сервер возвращает конфигурацию в LOGIN или присылает её обновление
  // в NOTIF_CONFIG. Не повторяем LOGIN, даже если конфигурации пока нет.
  Future<void> ensureCallConfig(Object session) async {
    _checkCallSession(session);
    _checkCallConfig();
  }

  void _checkCallConfig() {
    final config = callConfig;
    final server = config?['server'];
    final experiments = config?['experiments'];
    if (server is! Map ||
        server['calls-endpoint'] is! String ||
        (server['calls-endpoint'] as String).trim().isEmpty ||
        server['p2p-calls-enabled'] == false ||
        (experiments is Map && experiments['p2p-calls-enabled'] == false)) {
      throw MaxError(
        uiText("MAX не передал настройки звонков для этой сессии."),
      );
    }
  }

  Future<Map<String, dynamic>> callRpc(
    Object session,
    int opcode,
    Map<String, Object?>? payload,
  ) async {
    _checkCallSession(session);
    if (!(opcode == 158 && payload == null ||
        (opcode == 78 || opcode == 167) && payload != null)) {
      throw MaxError(uiText("Недопустимый запрос звонка."));
    }
    // Config can change while the user is granting camera/microphone access.
    // A hangup for an already started call must still be allowed.
    if (opcode != 167) _checkCallConfig();
    final response = await _request(opcode, payload, forCall: session);
    _checkCallSession(session);
    if (opcode == 158 && response.opcode == opcode) {
      if (response.cmd == 3) throw const CallTicketRejected();
      if (response.cmd == 1 && response.decoded is! Map) {
        throw const FormatException();
      }
    }
    if (response.cmd != 1 ||
        response.opcode != opcode ||
        response.decoded is! Map) {
      throw MaxError(uiText("MAX не подтвердил запрос звонка."));
    }
    return _asMap(response.decoded);
  }

  // ───────────────────────── keepalive ────────────────────────

  void _startKeepalive() {
    _keepalive?.cancel();
    _keepalive = Timer.periodic(_pingInterval, (_) => checkConnection());
    _idleProbe?.cancel();
    var observed = _received;
    if (!_useWss) {
      _idleProbe = Timer.periodic(const Duration(seconds: 90), (_) {
        final s = _socket;
        if (_foreground &&
            s != null &&
            observed == _received &&
            _state == MaxConnectionState.connected) {
          unawaited(_confirmLink(s));
        }
        observed = _received;
      });
    }
  }

  void _stopKeepalive() {
    _keepalive?.cancel();
    _keepalive = null;
    _idleProbe?.cancel();
    _idleProbe = null;
    ++_probeGeneration;
  }

  /// Idle MAX sessions need not answer every application-level PING.
  /// Do not tear down the connection simply because the chat is quiet.
  void checkConnection() {
    final s = _socket;
    if (!_networkAvailable ||
        s == null ||
        _closed ||
        _state != MaxConnectionState.connected) {
      return;
    }
    unawaited(
      _writeControl(
        s,
        MaxCodec.frame(seq: _nextSeq(), opcode: _pingOp, payload: const {}),
      ),
    );
  }

  Future<void> _writeControl(MaxTransport s, Uint8List data) async {
    try {
      await _writeSocket(s, data);
    } on MaxNotConnected {
      // Служебный ответ не повторяется в новой сессии.
    }
  }

  // IOSink запрещает add() во время flush(). Сериализуем только запись:
  // ответы на параллельные запросы по-прежнему могут прийти в любом порядке.
  Future<void> _writeSocket(
    MaxTransport s,
    Uint8List data, {
    bool Function()? valid,
  }) async {
    final before = _writeTail;
    final done = Completer<void>();
    _writeTail = done.future;
    try {
      if (before != null) await before;
      _checkSocket(s);
      if (valid != null && !valid()) {
        throw const MaxNotConnected('request expired');
      }
      try {
        s.add(data);
        await s.flush().timeout(const Duration(seconds: 15));
      } catch (_) {
        if (!_closed && identical(s, _socket)) {
          _handleDrop('Ошибка записи в сеть');
        }
        throw const MaxNotConnected('write failed');
      }
    } finally {
      if (identical(_writeTail, done.future)) _writeTail = null;
      done.complete();
    }
  }

  // ───────────────────────── messaging ────────────────────────

  /// Отправка сообщения (op 64). Сервер принимает ЛИБО [chatId] (существующий
  /// чат/группа/канал), ЛИБО [peerUserId] (новый диалог 1:1) — ровно один.
  /// [cid] — клиентский id ВНУТРИ message (findings: lzc.java); по нему дедупим
  /// эхо-push. Раньше форк клал peer userId в chatId → user.not.found.
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    assert(
      (chatId != null && chatId != 0) ||
          (peerUserId != null && peerUserId != 0),
      'sendMessage requires chatId or peerUserId',
    );
    final hasAttaches = attaches != null && attaches.isNotEmpty;
    final message = <String, Object?>{
      'cid': cid ?? DateTime.now().microsecondsSinceEpoch,
      'text': text,
    };
    // detectShare (превью ссылок) — только для чисто текстовых. Для media с
    // attaches поле не подтверждено findings — сохраняем доказанный payload.
    if (hasAttaches) {
      message['attaches'] = attaches;
    } else {
      message['detectShare'] = false;
    }
    if (replyToId != null) {
      // ключ reply не подтверждён в декомпиле — сервер либо примет, либо нет.
      message['replyTo'] = replyToId;
    }
    final payload = <String, Object?>{'message': message, 'notify': true};
    if (chatId != null && chatId != 0) {
      payload['chatId'] = chatId;
    } else {
      payload['userId'] = peerUserId;
    }
    final f = await _request(MaxOp.sendMessage, payload);
    if (f.cmd != 1) {
      if (f.cmd == 3) {
        String? reason;
        final d = f.decoded;
        if (d is Map) {
          final m = d.map((k, v) => MapEntry(k.toString(), v));
          reason = m['error']?.toString() ?? m['message']?.toString();
        }
        throw MaxRejected('send_message rejected', f.cmd, reason: reason);
      }
      throw MaxError('send_message cmd=${f.cmd}');
    }
    return _asMap(f.decoded);
  }

  Future<Map<String, dynamic>> forwardMessage(
    ForwardMessageRequest request,
  ) async {
    final frame = await _request(MaxOp.sendMessage, request.toPayload());
    if (frame.cmd == 3) {
      throw MaxRejected(uiText("MAX отклонил пересылку."), 3);
    }
    if (frame.cmd != 1) {
      throw MaxError(uiText("MAX не подтвердил пересылку."));
    }
    return _asMap(frame.decoded);
  }

  Future<void> typing(int chatId, {bool isTyping = true}) async {
    await _request(MaxOp.typing, {'chatId': chatId, 'typing': isTyping});
  }

  /// Редактирование уже отправленного сообщения (opcode 67).
  Future<Map<String, dynamic>> editMessage(
    int chatId,
    int messageId,
    String text, {
    List<Map<String, Object?>>? attaches,
  }) async {
    final payload = <String, Object?>{
      'chatId': chatId,
      'messageId': messageId,
      'text': text,
    };
    if (attaches != null) payload['attachments'] = attaches;
    final f = await _request(MaxOp.editMessage, payload);
    if (f.cmd != 1) throw MaxError('editMessage cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  // ───────────────────────── media ────────────────────────────

  /// Запрос upload-URL для фото. Возвращает декодированный ответ — клиент
  /// должен взять оттуда `url` (HTTP POST endpoint) и `photoToken`.
  /// Поле profile=true используется для аватарок.
  Future<Map<String, dynamic>> requestPhotoUpload({
    int count = 1,
    bool profile = false,
  }) async {
    final f = await _request(MaxOp.photoUpload, {
      'count': count,
      'profile': profile,
    });
    if (f.cmd != 1) throw MaxError('photoUpload cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// A voice ticket uses numeric flags. The reply supplies a videoId,
  /// which becomes audioId in both the readiness notification and message.
  Future<Map<String, dynamic>> requestAudioUpload() async {
    final f = await _request(MaxOp.videoUpload, {
      'count': 1,
      'type': 2,
      'uploaderType': 0,
    });
    if (f.cmd != 1) throw MaxError(uiText("Запрос загрузки аудио отклонён"));
    return _asMap(f.decoded);
  }

  /// A normal video uses count only. Video messages add numeric flags.
  Future<Map<String, dynamic>> requestVideoUpload({
    int count = 1,
    bool videoMessage = false,
  }) async {
    final f = await _request(MaxOp.videoUpload, {
      'count': count,
      if (videoMessage) 'type': 1,
      if (videoMessage) 'uploaderType': 0,
    });
    if (f.cmd != 1) throw MaxError('videoUpload cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// op 87 returns info[0] with the fileId and upload URL.
  Future<Map<String, dynamic>> requestFileUpload({int count = 1}) async {
    final f = await _request(MaxOp.fileUpload, {'count': count});
    if (f.cmd != 1) throw MaxError('fileUpload cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  // CONFIG.user is scoped to one verified LOGIN. In particular, an empty
  // LOGIN after a reconnect must never fall back to the previous snapshot.
  // CONFIG.server['invite-long'] is the complete invitation, not a profile
  // link. Keep it in memory for this verified session only.
  String? _invite;
  final _inviteEvents = StreamController<void>.broadcast();
  Stream<void> get inviteChanges => _inviteEvents.stream;
  String? get invitationText =>
      _privacyReady && callSession != null ? _invite : null;

  void _readInvitation(Object? config) {
    if (config is Map && !config.containsKey('server')) return;
    final server = config is Map ? config['server'] : null;
    if (server is Map && !server.containsKey('invite-long')) return;
    final value = server is Map ? server['invite-long'] : null;
    final valid =
        value is String &&
        value.length <= 16384 &&
        value.trim().isNotEmpty &&
        !value.runes.any(
          (c) =>
              (c < 32 && c != 9 && c != 10 && c != 13) ||
              (c >= 0xd800 && c <= 0xdfff),
        );
    final next = valid ? value : null;
    if (_invite == next) return;
    _invite = next;
    _inviteEvents.add(null);
  }

  final _privacyEvents = StreamController<void>.broadcast();
  int? _privacyOwner;
  Map<String, Object> _privacyValues = const {};
  Set<String>? _privacyPushesDuringWrite;

  bool get _privacyReady =>
      isConnected &&
      _state == MaxConnectionState.connected &&
      _privacyOwner != null &&
      _privacyOwner == _myProfileId &&
      _token != null;

  Map<String, Object> get privacySettings =>
      _privacyReady ? _privacyValues : const {};

  // Re-read on delivery so a delayed event cannot expose a prior account.
  Stream<Map<String, Object>> get privacyChanges =>
      _privacyEvents.stream.map((_) => privacySettings).distinct();

  void _resetPrivacy() {
    _readInvitation(null);
    _privacyOwner = null;
    _privacyPushesDuringWrite = null;
    _privacyValues = const {};
    _privacyEvents.add(null);
  }

  void _mergePrivacyConfig(Object? config) {
    if (_privacyOwner == null || _privacyOwner != _myProfileId) return;
    _readInvitation(config);
    final delta = readPrivacyFields(config);
    if (delta == null) {
      // An invalid protection flag must not leave an earlier permit active.
      _privacyPushesDuringWrite?.addAll(_privacyValues.keys);
      _privacyValues = const {};
      _privacyEvents.add(null);
    } else {
      _privacyPushesDuringWrite?.addAll(delta.keys);
      _publishPrivacy(delta);
    }
  }

  void _publishPrivacy(Map<String, Object> delta) {
    if (delta.isEmpty) return;
    _privacyValues = Map.unmodifiable({..._privacyValues, ...delta});
    _privacyEvents.add(null);
  }

  Future<bool> updatePrivacySetting(String key, Object value) =>
      _updatePrivacy({key: value});

  Future<bool> restrictPrivacyToContacts() async {
    final changes = privacyRestrictions(privacySettings);
    if (changes == null || _privacyPushesDuringWrite != null) return false;
    if (changes.isEmpty) return true;
    return _updatePrivacy(changes, verifyRestrictions: true);
  }

  Future<bool> _updatePrivacy(
    Map<String, Object> patch, {
    bool verifyRestrictions = false,
  }) async {
    if (!_privacyReady || _privacyPushesDuringWrite != null || patch.isEmpty) {
      return false;
    }
    for (final entry in patch.entries) {
      if (!canUpdatePrivacySetting(_privacyValues, entry.key) ||
          !isPrivacyChoice(entry.key, entry.value) ||
          _privacyValues[entry.key] == entry.value) {
        return false;
      }
    }
    // Unique per write and discarded on disconnect, even for the same user.
    final pushed = _privacyPushesDuringWrite = <String>{};
    bool current() =>
        _privacyReady && identical(_privacyPushesDuringWrite, pushed);
    // Once sent, an ambiguous result makes the old value unsafe to show
    // even after leaving this screen. Keep newer pushes and verified fields.
    var sent = false;
    Map<String, Object>? observed;
    try {
      final frame = await _request(
        22, // USER_SETTINGS
        {
          'settings': {'user': patch},
        },
        // A config or session change while queued may have revoked permission.
        canSend: () {
          if (!current() || pushed.isNotEmpty) return false;
          sent = true;
          return true;
        },
      );
      if (!current()) return false;
      if (frame.cmd == 3) {
        sent = false;
        return false;
      }
      if (frame.cmd != 1) return false;
      final fields = readPrivacyFields(frame.decoded, ack: true);
      if (fields == null) return false;
      observed = fields;
      // A later NOTIF_CONFIG can arrive before the socket flush completes.
      // A partial or empty ACK is not confirmation, even if old values match.
      _publishPrivacy({
        for (final e in fields.entries)
          if (!pushed.contains(e.key)) e.key: e.value,
      });
      if (verifyRestrictions &&
          privacyRestrictions(_privacyValues)?.isEmpty != true) {
        return false;
      }
      return patch.entries.every(
        (e) => fields[e.key] == e.value && _privacyValues[e.key] == e.value,
      );
    } on Exception {
      // An ambiguous write must never be replayed, even on reconnect.
      return false;
    } finally {
      if (current()) {
        _privacyPushesDuringWrite = null;
        if (sent) {
          final next = Map.of(_privacyValues);
          for (final key in patch.keys) {
            if (!pushed.contains(key) && observed?.containsKey(key) != true) {
              next.remove(key);
            }
          }
          if (next.length != _privacyValues.length) {
            _privacyValues = Map.unmodifiable(next);
            _privacyEvents.add(null);
          }
        }
      }
    }
  }

  /// Список активных сессий/устройств аккаунта (op 96 SESSIONS_INFO).
  /// Формат ответа уточняется по живому логу (парсер в декомпиле generic).
  Future<Map<String, dynamic>> sessionsInfo() async {
    final f = await _request(MaxOp.sessionsInfo, const <String, Object?>{});
    if (f.cmd != 1) throw MaxError('sessionsInfo cmd=${f.cmd}');
    final m = _asMap(f.decoded);
    return m;
  }

  /// Завершить сессии (op 97 SESSIONS_CLOSE). [sessionId] — закрыть одну
  /// конкретную; [exceptCurrent]=true — закрыть все, кроме текущей.
  Future<Map<String, dynamic>> closeSessions({
    int? sessionId,
    bool exceptCurrent = false,
  }) async {
    final payload = <String, Object?>{};
    if (sessionId != null) payload['sessionId'] = sessionId;
    if (exceptCurrent) payload['exceptCurrent'] = true;
    final f = await _request(MaxOp.sessionsClose, payload);
    if (f.cmd != 1) throw MaxError('sessionsClose cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Получить URL воспроизведения видео (opcode 83).
  Future<Map<String, dynamic>> requestVideoPlay({
    required int videoId,
    int? chatId,
    int? messageId,
    String? token,
  }) async {
    final payload = <String, Object?>{'videoId': videoId};
    if (chatId != null) payload['chatId'] = chatId;
    if (messageId != null) payload['messageId'] = messageId;
    if (token != null) payload['token'] = token;
    final f = await _request(MaxOp.videoPlay, payload);
    if (f.cmd != 1) throw MaxError('videoPlay cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Получить download URL для файла (opcode 88).
  Future<Map<String, dynamic>> requestFileDownload({
    required int fileId,
    required int chatId,
    required int messageId,
  }) async {
    final f = await _request(MaxOp.fileDownload, {
      'fileId': fileId,
      'chatId': chatId,
      'messageId': messageId,
    });
    if (f.cmd != 1) throw MaxError('fileDownload cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Список медиа конкретного чата (opcode 51). Используется для галереи.
  Future<Map<String, dynamic>> chatMedia({
    required int chatId,
    int? messageId,
    List<String> attachTypes = const ['PHOTO', 'VIDEO'],
    int forward = 50,
    int backward = 0,
  }) async {
    final payload = <String, Object?>{
      'chatId': chatId,
      'attachTypes': attachTypes,
      'forward': forward,
      'backward': backward,
    };
    if (messageId != null) payload['messageId'] = messageId;
    final f = await _request(MaxOp.chatMedia, payload);
    if (f.cmd != 1) throw MaxError('chatMedia cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Запрос транскрипции голосового/видео-сообщения (opcode 202).
  Future<Map<String, dynamic>> transcribeMedia({
    required int mediaId,
    required int chatId,
    required int messageId,
  }) async {
    final f = await _request(MaxOp.transcribeMedia, {
      'mediaId': mediaId,
      'chatId': chatId,
      'messageId': messageId,
    });
    if (f.cmd != 1) throw MaxError('transcribeMedia cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  ContactDirectory get contactDirectory => ContactDirectory(
    this,
    (session, opcode, payload) => _request(opcode, payload, forCall: session),
  );

  Future<Map<String, dynamic>> findContactByPhone(String phone) async {
    final number = contactPhone(phone);
    if (number == null) throw const FormatException('Invalid phone');
    final session = callSession;
    if (session == null) throw const MaxNotConnected('Contact session');
    final f = await _request(MaxOp.contactByPhone, {
      'phone': number,
    }, forCall: session);
    if (!identical(session, callSession)) throw StateError('Session changed');
    if (f.cmd != 1 || _contactFailure(f.decoded)) {
      throw _contactRejection(f.decoded);
    }
    return _parseContact(f);
  }

  Future<Map<String, dynamic>> contactInfo(List<int> ids) async {
    final f = await _request(MaxOp.contactInfo, {'contactIds': ids});
    if (f.cmd != 1) throw MaxError('contactInfo cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Сменить имя своего профиля (видно другим). Поля payload — как у
  /// официального клиента (декомпил defpackage/r2e.java: Tasks.Profile
  /// {requestId, firstName, lastName?, ...}). Опкод PROFILE (16) — тот же, что
  /// на чтение. Возвращает обновлённый профиль (для проверки).
  Future<Map<String, dynamic>> updateProfileName(
    String firstName, {
    String? lastName,
  }) async {
    final payload = <String, Object?>{
      'requestId': DateTime.now().millisecondsSinceEpoch,
      'firstName': firstName.trim(),
    };
    final ln = lastName?.trim() ?? '';
    if (ln.isNotEmpty) payload['lastName'] = ln;
    final f = await _request(MaxOp.profile, payload);
    if (f.cmd != 1) throw MaxError('updateProfile cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  /// Current PROFILE16 contract. Null means omit, an empty last name or bio
  /// explicitly clears that field. Never retry a write with an unknown outcome.
  Future<Map<String, dynamic>> updateOwnProfile({
    required int owner,
    required Object session,
    String? firstName,
    String? lastName,
    String? description,
    String? photoToken,
  }) async {
    bool current() =>
        owner > 0 && owner == myProfileId && identical(callSession, session);
    if (!current()) throw const MaxNotConnected('Profile changed');
    final payload = <String, Object?>{
      if (firstName != null) 'firstName': firstName.trim(),
      if (lastName != null) 'lastName': lastName.trim(),
      if (description != null) 'description': description,
      if (photoToken != null) ...{
        'photoToken': photoToken,
        'avatarType': 'USER_AVATAR',
      },
    };
    if (payload.isEmpty ||
        (firstName != null &&
            (firstName.trim().isEmpty || firstName.length > 59)) ||
        (lastName?.length ?? 0) > 59 ||
        (description?.length ?? 0) > 400 ||
        (photoToken != null && photoToken.trim().isEmpty)) {
      throw const FormatException('Invalid profile fields');
    }
    final frame = await _request(MaxOp.profile, payload, canSend: current);
    final data = _asMap(frame.decoded);
    final profile = data['profile'];
    final contact = profile is Map ? profile['contact'] : null;
    if (frame.cmd != 1 ||
        !current() ||
        contact is! Map ||
        contact['id'] is! int ||
        contact['id'] != owner) {
      throw const MaxError('Unconfirmed profile update');
    }
    return data;
  }

  Future<OwnStoriesPage> ownStories({
    required int owner,
    required Object session,
    int marker = 0,
  }) async {
    bool current() =>
        owner > 0 && myProfileId == owner && identical(session, callSession);
    if (!current()) throw const MaxNotConnected('Profile changed');
    if (marker < 0) throw const FormatException('Invalid story marker');
    final frame = await _request(MaxOp.storyArchive, {
      'owner': {'type': 0, 'ownerId': owner},
      'marker': marker,
      'count': 15,
    }, canSend: current);
    if (frame.cmd != 1 || !current()) {
      throw const MaxError('Story archive unavailable');
    }
    return decodeOwnStories(frame.decoded, owner);
  }

  Future<Map<String, dynamic>> chatInfo(List<int> ids) async {
    final session = callSession;
    final f = await _request(MaxOp.chatInfo, {'chatIds': ids});
    if (f.cmd != 1) throw MaxError('chatInfo cmd=${f.cmd}');
    // Explicitly refreshed metadata supersedes the initial LOGIN snapshot.
    if (session != null && identical(session, callSession)) {
      _usedLoginAnchors.addAll(ids);
    }
    return _asMap(f.decoded);
  }

  Future<Map<String, dynamic>> chatPage({
    required int marker,
    int count = 40,
  }) async {
    final session = callSession;
    if (session == null) throw const MaxNotConnected('No session');
    final frame = await _request(MaxOp.chatsList, {
      'marker': marker,
      'count': count,
    }, canSend: () => identical(session, callSession));
    if (frame.cmd != 1 || !identical(session, callSession)) {
      throw const MaxError('Chat list unavailable');
    }
    final page = _asMap(frame.decoded);
    if (page['chats'] is! List || page['error'] != null) {
      throw const MaxError('Invalid chat page');
    }
    return page;
  }

  // The history cursor is a server timestamp in milliseconds. A message ID,
  // a local outgoing draft and the device clock are not valid anchors.
  Future<({int? id, int time})?> latestHistoryHead(
    int chatId, {
    bool allowLoginSnapshot = false,
  }) async {
    final session = callSession;
    if (session == null) throw const MaxNotConnected('No session');
    Map? snapshot;
    if (allowLoginSnapshot &&
        sinceLastLogin < const Duration(seconds: 30) &&
        _usedLoginAnchors.add(chatId)) {
      final candidates = _lastSyncedChats?.whereType<Map>().where(
        (row) => row['id'] is int && row['id'] == chatId,
      );
      if (candidates != null && candidates.length == 1) {
        snapshot = candidates.single;
      }
    }
    if (snapshot?['lastMessage'] is! Map) {
      final info = await chatInfo([chatId]);
      final rows =
          info['chats'] ??
          info['items'] ??
          info['result'] ??
          [if (info['chat'] is Map) info['chat']];
      final matches =
          rows is List
              ? rows.whereType<Map>().where(
                (row) => maxWireInt(row['id']) == chatId,
              )
              : const <Map>[];
      if (matches.length != 1 || info['error'] != null) {
        throw const MaxError('Missing chat metadata');
      }
      snapshot = matches.single;
    }
    if (!identical(session, callSession)) {
      throw const MaxNotConnected('Session changed');
    }
    if (snapshot == null) throw const MaxError('Missing chat metadata');
    return _historyHead(snapshot, chatId);
  }

  ({int? id, int time})? _historyHead(Map snapshot, int chatId) {
    if (!_matchesHistoryChat(snapshot, chatId)) {
      throw const MaxError('Invalid chat metadata');
    }
    final last = snapshot['lastMessage'];
    if (last == null) return null;
    if (last is! Map ||
        (last['chatId'] != null && maxWireInt(last['chatId']) != chatId)) {
      throw const MaxError('Invalid last message');
    }
    final time = maxWireInt(last['time']);
    if (time == null || time <= 0 || time >= 8640000000000000) {
      throw const MaxError('Invalid history time');
    }
    // A service event or tombstone may bound a page, but we deliberately
    // don't create a visible message row for it.
    final hidden =
        last['removed'] == true ||
        last['deleted'] == true ||
        last['hidden'] == true ||
        const {
          'HIDDEN',
          'DELETED',
          'REMOVED',
        }.contains(last['status']?.toString().toUpperCase()) ||
        isServiceOnly(last['text'], last['attaches'] ?? last['attachments']);
    return (id: hidden ? null : maxWireInt(last['id']), time: time);
  }

  bool _matchesHistoryChat(Object? row, int chatId) =>
      row is Map &&
      maxWireInt(row['id']) == chatId &&
      (chatId != 0 || row['id'] is int) &&
      row['hidden'] != true &&
      row['deleted'] != true &&
      row['removed'] != true &&
      !const {
        'HIDDEN',
        'REMOVED',
        'DELETED',
        'LEFT',
        'KICKED',
        'CLOSED_BY_USER',
        'CLOSED',
      }.contains(row['status']?.toString().toUpperCase());

  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async {
    final session = callSession;
    if (session == null) throw const MaxNotConnected('No session');
    final from =
        fromTimeMs ??
        (await latestHistoryHead(chatId, allowLoginSnapshot: true))?.time;
    bool current() => identical(session, callSession);
    if (!current()) throw const MaxNotConnected('Session changed');
    if (from == null) return const [];
    if (from <= 0 || count <= 0) throw ArgumentError('Invalid history window');
    final f = await _request(MaxOp.chatHistory, {
      'chatId': chatId,
      'from': from,
      'forward': 0,
      'backward': count,
      'getMessages': true,
      'getChat': true,
    }, canSend: current);
    if (f.cmd != 1 || !current()) throw const MaxError('History unavailable');
    final m = _asMap(f.decoded);
    final msgs = m['messages'];
    // The same frame can contain a chat preview and nested forwarded messages.
    // Only take rows from the structured messages array for this conversation.
    if (msgs is! List ||
        m['error'] != null ||
        (m['chatId'] != null && maxWireInt(m['chatId']) != chatId) ||
        (m['chat'] != null && !_matchesHistoryChat(m['chat'], chatId))) {
      throw const MaxError('Invalid chat history');
    }
    final chat = m['chat'];
    if (fromTimeMs == null && chat is Map) {
      // A send on another client can occur between LOGIN/chatInfo and
      // this backward-only read. Follow a newer server cursor once. The
      // preview itself must never become a message, or reset older pages.
      ({int? id, int time})? head;
      try {
        head = _historyHead(chat, chatId);
      } on MaxError {
        // Optional metadata does not invalidate the messages array.
      }
      final tip = head;
      if (tip != null &&
          tip.time > from &&
          !msgs.whereType<Map>().any(
            (row) =>
                maxWireInt(row['time']) == tip.time &&
                (tip.id == null || maxWireInt(row['id']) == tip.id),
          )) {
        final latest = await chatHistory(
          chatId,
          fromTimeMs: tip.time,
          count: count,
        );
        if (latest.isNotEmpty) return latest;
      }
    }
    return msgs.whereType<Map>().map(_asMap).toList(growable: false);
  }

  Future<Map<String, dynamic>> currentProfile() async {
    final f = await _request(MaxOp.profile, {});
    if (f.cmd != 1) throw MaxError('profile cmd=${f.cmd}');
    return _asMap(f.decoded);
  }

  // ───────────────────────── internals ────────────────────────

  int _nextSeq() {
    if (_pending.length >= 65536) {
      throw MaxError(uiText("Слишком много запросов"));
    }
    while (_pending.containsKey(_seq)) {
      _seq = (_seq + 1) & 0xffff;
    }
    final seq = _seq;
    _seq = (_seq + 1) & 0xffff;
    return seq;
  }

  Future<MaxFrame> _request(
    int opcode,
    Map<String, Object?>? payload, {
    Object? forCall,
    bool Function()? canSend,
    bool forQr = false,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final s = _socket;
    if (s == null || _closed) throw const MaxNotConnected('socket is null');
    if (_qrStep != null && !forQr && opcode != MaxOp.init) {
      throw const MaxNotConnected('QR receiver');
    }
    if (!forQr &&
        _state != MaxConnectionState.connected &&
        !const {
          MaxOp.init,
          MaxOp.login,
          MaxOp.profile,
          MaxOp.authRequest,
          MaxOp.authConfirm,
          MaxOp.twoFa,
        }.contains(opcode)) {
      throw const MaxNotConnected('session not ready');
    }

    final seq = _nextSeq();
    final frame = MaxCodec.frame(seq: seq, opcode: opcode, payload: payload);
    final completer = Completer<MaxFrame>();
    _pending[seq] = (opcode: opcode, result: completer);
    try {
      // Сразу подписываемся на ответ и ошибку записи. При разрыве соединения
      // ответ может завершиться с ошибкой ещё до возврата flush().
      final result = await Future.wait<Object?>([
        completer.future,
        _writeSocket(
          s,
          frame,
          valid:
              () =>
                  identical(_pending[seq]?.result, completer) &&
                  (canSend == null || canSend()) &&
                  (forCall == null || identical(forCall, callSession)),
        ),
      ], eagerError: true).timeout(
        timeout,
        onTimeout: () => throw const MaxTimeout('request timeout'),
      );
      return result.first as MaxFrame;
    } on IOException {
      if (identical(s, _socket)) _handleDrop('Ошибка сети');
      rethrow;
    } finally {
      if (_pending[seq]?.result == completer) _pending.remove(seq);
    }
  }

  /// Распаковка тела кадра по флагу cof. LZ4 — чистый Dart. zstd (cof=0xFF)
  /// без нативной библиотеки не распакуем — логируем и отдаём сырое
  /// (такие кадры редки; основной трафик — LZ4 cof>0).
  Uint8List _decompressBody(int cof, int payloadLen, Uint8List body) {
    if (cof == 0 || body.isEmpty) return body;
    if (cof == 0xFF) {
      _log.w('zstd-кадр (cof=0xFF) не распакован — нет нативного zstd');
      return body;
    }
    try {
      return Lz4Block.decompress(body, payloadLen * cof);
    } catch (_) {
      _log.w('LZ4 decompress failed');
      return body;
    }
  }

  static MaxLoginFailed _handshakeFailure(MaxFrame f) {
    if (f.opcode == MaxOp.init) return const MaxLoginFailed('INIT refused');
    final dec = f.decoded;
    final reason = dec is Map ? dec['error']?.toString().toLowerCase() : null;
    if (const {
      'login.cred',
      'login.token',
      'fail_login_token',
    }.contains(reason)) {
      return const InvalidSession();
    }
    return const MaxLoginFailed('LOGIN refused');
  }

  void _onData(Uint8List chunk) {
    _bufferBuilder.add(chunk);
    while (true) {
      final buf = _bufferBuilder.toBytes();
      if (buf.length < 10) {
        _bufferBuilder
          ..clear()
          ..add(buf);
        return;
      }
      final cmd = buf[1];
      final seq = (buf[2] << 8) | buf[3];
      final opcode = (buf[4] << 8) | buf[5];
      final lenRaw = (buf[6] << 24) | (buf[7] << 16) | (buf[8] << 8) | buf[9];
      // Старший байт длины = флаг сжатия (cof): 0 нет, 0xFF zstd, >0 LZ4
      // (размер распаковки = payloadLen * cof). Источник: e1d.java/lp.java.
      final cof = (lenRaw >> 24) & 0xFF;
      final payloadLen = lenRaw & 0x00FFFFFF;
      const webLimit = 4 * 1024 * 1024;
      if (_qrStep != null &&
          (buf[0] != MaxProto.protoVersion || payloadLen > webLimit)) {
        _handleDrop('Недопустимый кадр QR-входа');
        return;
      }
      // Заголовок допускает размер распаковки почти в 4 ГБ.
      // Не резервируем такой буфер на телефоне при повреждённом ответе.
      if (cof != 0xFF && payloadLen * cof > 32 * 1024 * 1024) {
        _handleDrop('Ответ превышает допустимый размер');
        return;
      }
      final total = 10 + payloadLen;
      if (buf.length < total) {
        _bufferBuilder
          ..clear()
          ..add(buf);
        return;
      }

      final rawBody = Uint8List.sublistView(buf, 10, total);
      final Uint8List body;
      final Object? decoded;
      if (_qrStep != null) {
        // WEB binary v10 uses LZ4 even at 255. QR replies start directly
        // with MessagePack. Never interpret a malformed prefix as padding.
        try {
          body =
              cof == 0
                  ? Uint8List.fromList(rawBody)
                  : Lz4Block.decompress(
                    rawBody,
                    (payloadLen * cof).clamp(0, webLimit),
                  );
          decoded = body.isEmpty ? null : MaxCodec.unpackQr(body);
        } catch (_) {
          _handleDrop('Повреждённый ответ QR-входа');
          return;
        }
      } else {
        body = _decompressBody(cof, payloadLen, rawBody);
        decoded = MaxCodec.tryUnpack(
          body,
          wrappedIntegers: const {
            MaxOp.login,
            MaxOp.chatInfo,
            MaxOp.chatHistory,
            MaxOp.chatsList,
            _messageOp,
          }.contains(opcode),
        );
      }
      final frame = MaxFrame(
        cmd: cmd,
        seq: seq,
        opcode: opcode,
        body: body,
        decoded: decoded,
      );

      // переложить остаток обратно в builder
      _bufferBuilder.clear();
      if (buf.length > total) {
        _bufferBuilder.add(Uint8List.sublistView(buf, total));
      }

      if (cmd != 0) {
        if (opcode == _pingOp && cmd == 1) _pingReplies++;
        final waiter = _pending[seq];
        if ((cmd == 1 || cmd == 3) &&
            waiter != null &&
            waiter.opcode == opcode) {
          _pending.remove(seq);
          // A matched refusal takes precedence even when the peer closes
          // immediately and the outgoing write has not finished flushing.
          if (cmd == 3 && (opcode == MaxOp.login || opcode == MaxOp.init)) {
            waiter.result.completeError(_handshakeFailure(frame));
            continue;
          }
          if (cmd == 1 && opcode == MaxOp.login) _afterLogin = [];
          waiter.result.complete(frame);
        }
        // Просроченный ответ не должен создавать новый чат.
        continue;
      }
      final socket = _socket;
      if (socket == null || _closed) return;
      if (opcode == _pingOp) {
        final pong = Uint8List(10);
        pong[0] = MaxProto.protoVersion;
        pong[1] = 1;
        pong[2] = seq >> 8;
        pong[3] = seq & 255;
        pong[5] = _pingOp;
        unawaited(_writeControl(socket, pong));
        continue;
      }
      final queued = _afterLogin;
      if (queued == null && _state != MaxConnectionState.connected) continue;
      if (opcode == _logoutOp) {
        unawaited(close());
        _authInvalid?.call();
        return;
      }
      if (opcode == 137) {
        // Ignore pushes received before login was verified. Never ACK these
        // as messages or start a media session from the socket reader.
        if (queued == null && identical(socket, _socket)) {
          _callSession?.invitations.offer(this, frame.decoded);
        }
        continue;
      }
      if (opcode != _messageOp &&
          opcode != 134 &&
          opcode != MaxOp.notifAttach) {
        continue;
      }
      if (queued != null) {
        final size = queued.fold<int>(body.length, (n, f) => n + f.body.length);
        if (queued.length >= 32 || size > 1024 * 1024) {
          _handleDrop('Слишком много событий при входе');
          return;
        }
        queued.add(frame);
      } else {
        _dispatchPush(socket, frame);
      }
    }
  }

  void _dispatchPush(MaxTransport socket, MaxFrame frame) {
    final decoded = frame.decoded;
    if (frame.opcode == MaxOp.notifAttach) {
      if (decoded is Map && _uploadReady.hasListener) {
        final error = decoded['error'];
        final success =
            error == null || error == '' || error == false || error == 0;
        for (final field in const ['audioId', 'fileId', 'videoId']) {
          final id = maxWireInt(decoded[field]);
          if (id == null || id == 0) continue;
          _uploadReady.add((field: field, id: id, success: success));
        }
      }
      return;
    }
    if (frame.opcode == 134) {
      if (decoded is Map && decoded.containsKey('config')) {
        final error =
            decoded['success'] == false ||
            decoded['ok'] == false ||
            _hasAuthError(decoded['error']) ||
            _hasAuthError(decoded['errorCode']);
        _mergePrivacyConfig(error ? null : decoded['config']);
        _mergeCallConfig(decoded['config']);
      }
      return;
    }
    if (decoded is Map &&
        decoded['chatId'] is int &&
        decoded['message'] is Map) {
      final messageId = (decoded['message'] as Map)['id'];
      if (messageId is int) {
        final ack = MaxCodec.frame(
          seq: frame.seq,
          opcode: frame.opcode,
          payload: {'chatId': decoded['chatId'], 'messageId': messageId},
        )..[1] = 1;
        unawaited(_writeControl(socket, ack));
      }
    }
    final msg = _parsePush(frame);
    if (msg != null && !_pushCtrl.isClosed) {
      _pushCtrl.add(msg);
    }
  }

  void _handleDrop(String reason) {
    if (_socket == null) return;
    if (!_closed && _token != null) {
      if (_state == MaxConnectionState.connected) {
        _dropCount++;
        _lastDrop = reason;
        _retryError = null;
      } else {
        _retryError = reason;
      }
    }
    unawaited(_disconnect());
    if (_closed || _token == null) {
      _emitState(MaxConnectionState.disconnected);
      return;
    }
    _emitState(MaxConnectionState.reconnecting);
    _reconnect.start();
  }

  void _failAllPending(Object error) {
    for (final c in _pending.values) {
      if (!c.result.isCompleted) c.result.completeError(error);
    }
    _pending.clear();
  }

  Map<String, dynamic> _asMap(Object? d) {
    if (d is Map) {
      return d.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {};
  }

  IncomingMessage? _parsePush(MaxFrame f) {
    int? chatId;
    String? text;
    int? sender;
    int? msgId;
    int? timeMs;
    var attaches = const <Map<String, dynamic>>[];
    int? cid;

    final d = f.decoded;
    if (d is Map) {
      final dm = d.map((k, v) => MapEntry(k.toString(), v));
      chatId = _toInt(dm['chatId']);
      final m = dm['message'];
      if (chatId == 0) {
        final message = m is Map ? m : dm;
        if (message.containsKey('chatId') &&
            (message['chatId'] is! int || message['chatId'] != 0)) {
          return null;
        }
        if (dm['chatId'] is! int ||
            message['sender'] is! int ||
            message['sender'] != _myProfileId ||
            message['id'] is! int ||
            message['id'] == 0) {
          return null;
        }
      }
      if (m is Map) {
        final mm = m.map((k, v) => MapEntry(k.toString(), v));
        text = mm['text']?.toString();
        if (text == null || text.isEmpty) text = forwardCaption(mm);
        sender = _toInt(mm['sender']);
        msgId = _toInt(mm['id']);
        timeMs = _toInt(mm['time']);
        cid = _toInt(mm['cid']);
        final at = mm['attaches'] ?? mm['attachments'];
        if (at is List) {
          attaches = at
              .whereType<Map>()
              .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
              .toList(growable: false);
        }
      } else {
        text = dm['text']?.toString();
        if (text == null || text.isEmpty) text = forwardCaption(dm);
        sender = _toInt(dm['sender']);
        msgId = _toInt(dm['id']);
        timeMs = _toInt(dm['time']);
        cid = _toInt(dm['cid']);
      }
    }

    // Не извлекаем chatId или text из произвольного вложенного поля
    // (например, из цитаты или служебного вложения).
    if (chatId == null) return null;
    final hasContent = (text != null && text.isNotEmpty) || attaches.isNotEmpty;
    if (!hasContent) return null;
    return IncomingMessage(
      chatId: chatId,
      messageId: msgId,
      sender: sender,
      text: text ?? '',
      timeMs: timeMs,
      raw: f.body,
      attaches: attaches,
      cid: cid,
    );
  }

  Map<String, dynamic> _parseContact(MaxFrame f) {
    const invalid = MaxError('Не удалось однозначно определить контакт.');
    final data = f.decoded;
    if (data is! Map) throw invalid;
    Map? person;
    for (final key in const ['contact', 'contacts', 'user']) {
      Object? value = data[key];
      if (value == null) continue;
      if (value is List) {
        if (value.isEmpty) continue;
        if (value.length != 1) throw invalid;
        value = value.single;
      }
      if (value is! Map || person != null) throw invalid;
      person = value;
    }
    if (person == null && data.containsKey('id') && data.containsKey('phone')) {
      person = data;
    }
    if (person == null || !_availableContact(data)) throw invalid;
    final mm = _asMap(person);
    final id = maxWireInt(mm['id']);
    if (id == null || id <= 0 || !_availableContact(mm)) throw invalid;
    final profile = LoginContacts.readProfile(id, mm, includePhone: false);
    final avatar = displayAvatarUrl(mm);
    return {
      'id': id,
      'name': profile?.name ?? displayContactName(mm),
      if (profile != null) 'aliases': profile.aliases,
      'phone': _wirePhone(mm['phone']),
      'savedInMax': _inAddressBook(mm),
      if (avatar != null || isAvatarRemoved(mm)) 'avatarUrl': avatar,
    };
  }

  static int? _toInt(Object? v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }
}

/// Only one automatic retry loop can own a connection at a time.
class _ReconnectManager {
  _ReconnectManager(this._client, this._log, [ReconnectPolicy? policy])
    : _policy = policy ?? ReconnectPolicy();

  final MaxClient _client;
  final Logger _log;
  final ReconnectPolicy _policy;

  int _attempt = 0;
  int _generation = 0;
  bool _running = false;
  bool _cancelled = false;
  Timer? _timer;
  Duration? _due;
  Duration? _lastAttempt;
  Duration? _cooldownUntil;
  int get remaining {
    final due = _due;
    if (!_running) return -1;
    if (due == null) return 0;
    return ((due - _clock.elapsed).inMilliseconds.clamp(0, 86400000) + 999) ~/
        1000;
  }

  // Keep the deadline and retry budget, including any server cooldown.
  // Never close a working socket or start a second login on resume.
  void pause() {
    _timer?.cancel();
    _timer = null;
  }

  void retrySooner() {
    if (!_client._canReconnect) return;
    if (!_running) start();
    if (!_running || _due == null) return;
    _timer ??= Timer(_due! - _clock.elapsed, _tryReconnect);
    _pruneWindow();
    if (_cooldownUntil != null && _clock.elapsed < _cooldownUntil!) return;
    if (_policy.breakerTripped(_attempts.length)) return;
    var wait = _policy.authThrottle(_client.sinceLastLogin);
    if (_lastAttempt != null) {
      final minDelay = _policy.base - (_clock.elapsed - _lastAttempt!);
      if (minDelay > wait) wait = minDelay;
    }
    if (_clock.elapsed + wait >= _due!) return;
    _timer?.cancel();
    _due = _clock.elapsed + wait;
    _timer = Timer(wait, _tryReconnect);
  }

  /// Монотонные часы + времена попыток для предохранителя (флаппинг).
  Stopwatch get _clock => _client._clock;
  final List<Duration> _attempts = <Duration>[];

  // Count attempts that reached LOGIN even if an acknowledgement never
  // arrives. An unavailable network during connect/INIT does not count.
  void noteLogin() {
    if (!_running) return;
    _pruneWindow();
    _attempts.add(_clock.elapsed);
  }

  /// Запускает цикл переподключения, если он ещё не запущен.
  void start() {
    if (_running || _cancelled || _client._closed) return;
    _running = true;
    _attempt = 0;
    _schedule();
  }

  /// Останавливает цикл. Вызывается из [MaxClient.close].
  void cancel() {
    _generation++;
    _cancelled = true;
    _running = false;
    _timer?.cancel();
    _timer = null;
    _due = null;
    _lastAttempt = null;
    _cooldownUntil = null;
    _attempts.clear();
  }

  /// Снять «навсегда»-отмену после успешного LOGIN. Без этого однажды
  /// поставленный мёртвым токеном [_cancelled] навсегда глушил авто-реконнект,
  /// и после повторного входа дроп сети уже не переподключался (socket null,
  /// отправки висли в очереди). Сам цикл не запускаем — следующий дроп вызовет
  /// [start]. _running не трогаем (им владеет активный цикл [_tryReconnect]).
  void rearm() {
    _cancelled = false;
  }

  void _pruneWindow() {
    final cutoff = _clock.elapsed - _policy.breakerWindow;
    _attempts.removeWhere((t) => t < cutoff);
  }

  void _schedule() {
    pause();
    _pruneWindow();
    final delay = _policy.nextDelay(
      attempt: _attempt,
      sinceLastLogin: _client.sinceLastLogin,
      attemptsInWindow: _attempts.length,
    );
    _log.i(
      'reconnect через ${delay.inSeconds}s (попытка $_attempt, '
      'в окне ${_attempts.length}, с LOGIN ${_client.sinceLastLogin.inSeconds}s)',
    );
    _due = _clock.elapsed + delay;
    _cooldownUntil = _policy.breakerTripped(_attempts.length) ? _due : null;
    if (_client._canReconnect) _timer = Timer(delay, _tryReconnect);
  }

  Future<void> _tryReconnect() async {
    final generation = _generation;
    _timer = null;
    if (!_client._canReconnect) return;
    _due = null;
    _lastAttempt = _clock.elapsed;
    if (_cancelled || _client._closed) {
      _running = false;
      return;
    }
    try {
      await _client.reconnect();
      if (generation != _generation) return;
      _log.i('reconnect succeeded');
      _attempt = 0;
      _running = false;
      // При разрыве сразу после LOGIN следующий цикл мог не стартовать.
      if (!_client.isConnected) start();
    } catch (e) {
      _log.w('reconnect attempt failed');
      if (generation != _generation || _cancelled || _client._closed) return;
      // Токен мёртв (FAIL_LOGIN_TOKEN / login.cred / login.token) — нет смысла
      // долбить сервер протухшим токеном. Останавливаем цикл, чистим токен и
      // сигналим, чтобы UI вышел на экран входа.
      if (e is InvalidSession) {
        unawaited(_client.close());
        _client._authInvalid?.call();
        return;
      }
      _client._retryError = switch (e) {
        HandshakeException() => 'Не удалось установить защищённое соединение',
        SocketException() => 'Сеть недоступна',
        MaxTimeout() || TimeoutException() => 'Нет ответа от MAX',
        MaxLoginFailed() => 'MAX не подтвердил вход',
        _ => 'Не удалось восстановить соединение',
      };
      await _client._disconnect();
      if (generation != _generation) return;
      if (e is MaxLoginFailed) {
        // Keep the local session on an inconclusive rejection. Never
        // retry a refused login just because a route or app state changed.
        _running = false;
        _client._emitState(MaxConnectionState.loginPaused);
        return;
      }
      _attempt++;
      if (!_cancelled && !_client._closed) {
        _client._emitState(MaxConnectionState.reconnecting);
        _schedule();
      } else {
        _running = false;
      }
    }
  }
}
