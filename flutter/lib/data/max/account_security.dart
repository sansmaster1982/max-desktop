part of 'max_client.dart';

/// Share the cooldown across screens. No password, email, hint or challenge
/// is retained by this flow between submissions.
extension AccountSecurityApi on MaxClient {
  static final _flows = Expando<AccountPasswordFlow>();

  AccountPasswordFlow get accountPasswordFlow =>
      _flows[this] ??= AccountPasswordFlow(
        session: () => callSession,
        owner: () => myProfileId,
        connectionChanges: connectionState,
        request: (login, op, payload) => _request(op, payload, forCall: login),
      );

  Future<bool> accountPasswordEnabled() => accountPasswordFlow.enabled();
}

/// Initial setup requires an explicit disabled flag or an empty options
/// list on the authenticated user's profile. Indirect evidence is UI-only.
enum AccountPasswordStatus {
  enabled,
  disabled,
  noPasswordOption,
  offInProfile,
  unreported;

  bool get canVerify => this == enabled || this == unreported;
}

/// Kept by the open email screen only. The flow retains an opaque identity,
/// not the address, the server challenge, the password or the email code.
final class RecoveryEmailChallenge {
  RecoveryEmailChallenge._(
    this._session,
    this._owner,
    this._track,
    this._email,
    this._length,
  );
  final Object _id = Object();
  final Object _session;
  final int _owner;
  final String _track;
  final String _email;
  final int? _length;
  int? get codeLength => _length;
}

final class AccountPasswordError implements Exception {
  const AccountPasswordError(this.message, {this.stop = false, this.status});
  final String message;
  final bool stop;
  final String? status;

  @override
  String toString() => message;
}

/// The identity is minted once per confirmed LOGIN. A reconnect, even to the
/// same account, invalidates the form as well as in-flight password changes.
final class AccountPasswordFlow {
  AccountPasswordFlow({
    required Object? Function() session,
    int? Function()? owner,
    this.connectionChanges,
    required Future<MaxFrame> Function(Object, int, Map<String, Object?>)
    request,
  }) : _session = session,
       _owner = owner,
       _request = request;

  final Object? Function() _session;
  final int? Function()? _owner;
  final Stream<MaxConnectionState>? connectionChanges;
  int? get profileId => _owner?.call();
  final Future<MaxFrame> Function(Object, int, Map<String, Object?>) _request;
  final _clock = Stopwatch()..start();
  Duration _notBefore = Duration.zero;
  bool _saving = false;
  Object? _pendingEmail;
  static const _sendCode = 109;
  static const _confirmCode = 110;

  static const _details = 104;
  static const _create = 112;
  static const _verify = 113;
  static const _set = 111;

  static AccountPasswordError get _unavailable => AccountPasswordError(
    uiText(
      "Не удалось получить ответ от MAX. Проверьте подключение и откройте раздел заново.",
    ),
    status: uiText("Нет ответа"),
    stop: true,
  );
  static AccountPasswordError get _denied => AccountPasswordError(
    uiText("MAX отклонил запрос о состоянии пароля для этого сеанса."),
    status: uiText("Запрос отклонён"),
    stop: true,
  );
  static AccountPasswordError get _malformed => AccountPasswordError(
    uiText("Не удалось прочитать ответ MAX о состоянии пароля."),
    status: uiText("Ошибка ответа"),
    stop: true,
  );
  static AccountPasswordError get _missing => AccountPasswordError(
    uiText("MAX не передал состояние пароля в ответе."),
    status: uiText("Статус неизвестен"),
    stop: true,
  );
  static AccountPasswordError get _changed => AccountPasswordError(
    uiText("Подключение изменилось. Откройте раздел заново."),
    stop: true,
  );
  static AccountPasswordError get _unknown => AccountPasswordError(
    uiText(
      "Не удалось подтвердить изменение. Запрос не повторяли. Проверьте пароль в приложении MAX.",
    ),
    stop: true,
  );

  Object? get session => _session();
  bool get web => MaxClient.callSessionLabel(session) == 'WEB';

  bool canCreate(AccountPasswordStatus status) {
    final owner = profileId;
    return (status == AccountPasswordStatus.disabled ||
            status == AccountPasswordStatus.noPasswordOption) &&
        owner != null &&
        owner > 0 &&
        const {'ANDROID', 'IOS'}.contains(MaxClient.callSessionLabel(session));
  }

  void _guard(Object? login) {
    if (login == null || !identical(login, session)) throw _changed;
  }

  void _delay(int seconds) {
    final limit = _clock.elapsed + Duration(seconds: seconds);
    if (limit > _notBefore) _notBefore = limit;
  }

  void _checkCooldown() {
    final remaining = (_notBefore - _clock.elapsed).inMilliseconds;
    if (remaining > 0) {
      final seconds = (remaining / 1000).ceil();
      throw AccountPasswordError(
        uiText("Подождите ещё {0} с перед следующей попыткой.", [seconds]),
      );
    }
  }

  Future<Map> _step(Object login, int op, Map<String, Object?> payload) async {
    _guard(login);
    final isWrite = op == _set || op == _confirmCode;
    final MaxFrame frame;
    try {
      frame = await _request(login, op, payload);
    } catch (_) {
      if (isWrite) throw _unknown;
      if (op == _sendCode) {
        throw AccountPasswordError(
          uiText(
            "Нет ответа от MAX. Письмо могло прийти. Повторный запрос не отправляли.",
          ),
          stop: true,
        );
      }
      throw _unavailable;
    }
    if (!identical(login, session) || frame.opcode != op) {
      throw isWrite ? _unknown : _changed;
    }
    // Read security replies from the beginning, never from a partial map
    // found by skipping an undecodable MessagePack prefix.
    Object? data = frame.decoded;
    if (frame.body.isNotEmpty) {
      try {
        data = MaxCodec.unpackQr(frame.body);
      } catch (_) {
        if (isWrite) throw _unknown;
        if (op == _details && frame.cmd == 3) throw _denied;
        throw _malformed;
      }
    }
    final map = data is Map ? data : const {};
    // A successful envelope can still carry a denial in the security
    // object. Apply the same checks to every layer used by the operation.
    final profile = map['profile'];
    final contact = (profile is Map ? profile : map)['contact'];
    final password = map['password'];
    var denied = frame.cmd != 1;
    var blocked = false;
    for (final part in [
      map,
      if (password is Map) password,
      if (op == MaxOp.profile && profile is Map) profile,
      if (op == MaxOp.profile && contact is Map) contact,
    ]) {
      if (part.containsKey('blockingDuration')) {
        final duration = part['blockingDuration'];
        if (duration is! int || duration < 0) {
          throw isWrite ? _unknown : _malformed;
        }
        if (duration > 0) {
          _delay(duration.clamp(30, 2147483647));
          blocked = true;
        }
      }
      if (const [
            'error',
            'errorCode',
            'errors',
            'errorMessage',
          ].any((key) => MaxClient._hasAuthError(part[key])) ||
          const [
            'success',
            'ok',
            'valid',
            'verified',
          ].any((key) => part.containsKey(key) && part[key] != true)) {
        denied = true;
      }
    }
    if (blocked) {
      if (isWrite) throw _unknown;
      // A successful email send carries a resend timer. The code from
      // that email can still be entered immediately.
      if (op != _sendCode || denied) _checkCooldown();
    }
    if (denied) {
      if (op == _details || op == MaxOp.profile) throw _denied;
      if (op == _confirmCode) {
        throw AccountPasswordError(
          uiText(
            "MAX не подтвердил код из письма. Проверьте адрес и начните заново.",
          ),
        );
      }
      throw AccountPasswordError(
        op == _verify
            ? uiText("MAX не подтвердил текущий пароль.")
            : uiText(
              "MAX отклонил запрос. Проверьте настройки в приложении MAX.",
            ),
      );
    }
    // Windows accepts an empty successful ACK. Undecodable data is not one.
    if (data is! Map && !(data == null && frame.body.isEmpty && isWrite)) {
      throw isWrite ? _unknown : _malformed;
    }
    if (op == _set) {
      final details = map['password'];
      if ((map.containsKey('enabled') && map['enabled'] != true) ||
          (map.containsKey('password') && details is! Map) ||
          (details is Map &&
              details.containsKey('enabled') &&
              details['enabled'] != true)) {
        throw _unknown;
      }
    }
    return map;
  }

  Future<bool> enabled() async => switch (await readStatus()) {
    AccountPasswordStatus.enabled => true,
    AccountPasswordStatus.disabled ||
    AccountPasswordStatus.noPasswordOption ||
    AccountPasswordStatus.offInProfile => false,
    AccountPasswordStatus.unreported => throw _missing,
  };

  static bool _fullContact(Object? contact) {
    if (contact is! Map) return false;
    final phone = contact['phone'];
    if ((phone is String || phone is int) &&
        RegExp(r'^\+?[0-9]{7,15}$').hasMatch(phone.toString())) {
      return true;
    }
    final names = contact['names'];
    return names is List &&
        names.isNotEmpty &&
        names.every(
          (name) =>
              name is Map &&
              const ['name', 'firstName', 'lastName'].any(
                (key) =>
                    name[key] is String &&
                    (name[key] as String).trim().isNotEmpty,
              ),
        );
  }

  Future<AccountPasswordStatus> readStatus() async {
    final login = session;
    if (login == null) throw _unavailable;
    final owner = _owner?.call();
    final response = await _step(login, _details, const {});
    _guard(login);
    if (owner != profileId) throw _changed;
    final password =
        response.containsKey('password') ? response['password'] : response;
    if (password is! Map ||
        (response.containsKey('enabled') &&
            (response['enabled'] is! bool ||
                password['enabled'] != response['enabled']))) {
      throw _malformed;
    }
    if (!password.containsKey('enabled')) {
      // MAX Android 26.45 checks SECOND_FACTOR_PASSWORD_ENABLED (2) in
      // profileOptions. Its profile decoder starts with an empty list.
      if (owner == null || owner <= 0 || owner != _owner?.call()) {
        throw _missing;
      }
      final result = await _step(login, MaxOp.profile, const {});
      _guard(login);
      final profile =
          result.containsKey('profile') ? result['profile'] : result;
      if (profile is! Map || owner != profileId) throw _changed;
      final contact = profile['contact'];
      if ((profile.containsKey('id') &&
              MaxClient._profileId(profile) != owner) ||
          (profile.containsKey('contact') && contact is! Map) ||
          MaxClient._profileId(contact is Map ? contact : profile) != owner) {
        throw _changed;
      }
      final options = profile['profileOptions'];
      if (profile.containsKey('profileOptions')) {
        if (options is! List ||
            options.any((item) => item is! int || item <= 0)) {
          throw _malformed;
        }
        if (options.contains(2)) return AccountPasswordStatus.enabled;
        if (options.contains(3) || options.contains(4)) {
          return AccountPasswordStatus.unreported;
        }
      } else if (!_fullContact(profile['contact'])) {
        return AccountPasswordStatus.unreported;
      }
      for (final source in [response, password]) {
        if (const [
          'email',
          'hint',
        ].any((key) => source[key] != null && source[key] != '')) {
          return AccountPasswordStatus.unreported;
        }
      }
      if (options is List && options.isEmpty) {
        // Only a direct, unambiguous match to the authenticated contact
        // qualifies. Never fill in missing fields from cached profile data.
        if (contact is! Map || contact['id'] is! int) {
          return AccountPasswordStatus.unreported;
        }
        for (final source in [
          if (!identical(result, profile)) result,
          profile,
          contact,
        ]) {
          if ((source.containsKey('id') &&
                  (source['id'] is! int || source['id'] != owner)) ||
              (source.containsKey('profile') && !identical(source, result)) ||
              (!identical(source, profile) &&
                  (source.containsKey('profileOptions') ||
                      source.containsKey('contact'))) ||
              source.containsKey('password')) {
            return AccountPasswordStatus.unreported;
          }
        }
        return AccountPasswordStatus.noPasswordOption;
      }
      return AccountPasswordStatus.offInProfile;
    }
    final value = password['enabled'];
    if (value is! bool) throw _malformed;
    return value
        ? AccountPasswordStatus.enabled
        : AccountPasswordStatus.disabled;
  }

  static String _track(Map reply) {
    final value = reply['trackId'];
    if (value is! String ||
        value.trim().isEmpty ||
        value.length > 4096 ||
        value.trim() != value ||
        value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw AccountPasswordError(
        uiText("MAX не подтвердил проверку. Откройте раздел заново."),
        stop: true,
      );
    }
    return value;
  }

  /// Use the current password only for MAX's verification step. Never send
  /// the address before the server has acknowledged the active session.
  Future<RecoveryEmailChallenge> requestEmailCode({
    required Object login,
    required AccountPasswordStatus expected,
    required String current,
    required String email,
  }) async {
    _guard(login);
    final owner = profileId;
    if (owner == null || owner <= 0) throw _changed;
    if (!expected.canVerify || current.isEmpty) {
      throw AccountPasswordError(
        uiText("Сначала установите пароль для входа и введите его."),
      );
    }
    final address = email.trim();
    if (address.length > 254 ||
        !RegExp(r'^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$').hasMatch(address) ||
        address.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw AccountPasswordError(uiText("Проверьте адрес электронной почты."));
    }
    if (_saving) throw AccountPasswordError(uiText("Запрос уже отправлен."));
    _checkCooldown();
    _saving = true;
    _pendingEmail = null;
    void checkOwner() {
      _guard(login);
      if (owner != profileId) throw _changed;
    }

    try {
      if (await readStatus() != expected) throw _changed;
      checkOwner();
      _checkCooldown();
      _delay(30);
      final start = _track(await _step(login, _create, const {'type': 0}));
      checkOwner();
      final verified = _track(
        await _step(login, _verify, {'trackId': start, 'password': current}),
      );
      checkOwner();
      final sent = await _step(login, _sendCode, {
        'trackId': verified,
        'email': address,
      });
      checkOwner();
      final size = sent['codeLength'];
      if (size != null && (size is! int || size < 4 || size > 12)) {
        throw _malformed;
      }
      if (!sent.containsKey('trackId') && size == null) {
        throw AccountPasswordError(
          uiText(
            "MAX не подтвердил отправку кода. Повторный запрос не отправляли.",
          ),
          stop: true,
        );
      }
      final track = sent.containsKey('trackId') ? _track(sent) : verified;
      final challenge = RecoveryEmailChallenge._(
        login,
        owner,
        track,
        address,
        size as int?,
      );
      _pendingEmail = challenge._id;
      return challenge;
    } finally {
      _saving = false;
    }
  }

  void cancelEmail(RecoveryEmailChallenge challenge) {
    if (identical(_pendingEmail, challenge._id)) _pendingEmail = null;
  }

  Future<bool> confirmEmail({
    required RecoveryEmailChallenge challenge,
    required String code,
  }) async {
    if (_saving) throw AccountPasswordError(uiText("Запрос уже отправлен."));
    if (!identical(_pendingEmail, challenge._id)) throw _changed;
    _pendingEmail = null;
    final login = challenge._session;
    _guard(login);
    if (challenge._owner != profileId) throw _changed;
    final digits = code.trim();
    if (!RegExp(r'^[0-9]{4,12}$').hasMatch(digits) ||
        (challenge._length != null && challenge._length != digits.length)) {
      throw AccountPasswordError(
        uiText("Проверьте длину кода из письма. Запросите новый код."),
      );
    }
    _saving = true;
    try {
      await _step(login, _confirmCode, {
        'trackId': challenge._track,
        'verifyCode': digits,
      });
      if (challenge._owner != profileId) throw _unknown;
      // A success ACK can acknowledge just the code. Only a fresh match
      // for the requested address is evidence of the actual binding.
      try {
        final reply = await _step(login, _details, const {});
        final password =
            reply.containsKey('password') ? reply['password'] : reply;
        if (password is! Map ||
            password['enabled'] != true ||
            (reply.containsKey('enabled') && reply['enabled'] != true) ||
            challenge._owner != profileId) {
          return false;
        }
        final actual = password['email'];
        return actual is String &&
            actual.toLowerCase() == challenge._email.toLowerCase();
      } on AccountPasswordError {
        return false;
      }
    } finally {
      _saving = false;
    }
  }

  Future<void> save({
    required Object login,
    required AccountPasswordStatus expected,
    required String password,
    required String current,
    String hint = '',
  }) async {
    _guard(login);
    final owner = profileId;
    if (owner == null || owner <= 0) throw _changed;
    void checkOwner() {
      _guard(login);
      if (owner != profileId) throw _changed;
    }

    final change = expected.canVerify;
    if (_saving) throw AccountPasswordError(uiText("Запрос уже отправлен."));
    if (!change && !canCreate(expected)) {
      if (expected == AccountPasswordStatus.offInProfile) throw _missing;
      throw AccountPasswordError(
        uiText(
          "В этой сессии пароль можно установить только в приложении MAX.",
        ),
        stop: true,
      );
    }
    if (change && current.isEmpty) {
      throw AccountPasswordError(uiText("Введите текущий пароль."));
    }
    if (password.trim().isEmpty || (change && password == current)) {
      throw AccountPasswordError(uiText("Придумайте новый пароль."));
    }
    final cleanHint = hint.trim();
    if (cleanHint.contains(password) ||
        (current.isNotEmpty && cleanHint.contains(current))) {
      throw AccountPasswordError(uiText("Не указывайте пароль в подсказке."));
    }
    _checkCooldown();
    _saving = true;
    _pendingEmail = null;
    try {
      // Never infer an initial SET from a failed or stale status response.
      if (await readStatus() != expected) {
        throw AccountPasswordError(
          uiText("Настройки пароля изменились. Откройте раздел заново."),
          stop: true,
        );
      }
      checkOwner();
      if (!change && !canCreate(expected)) throw _changed;
      _checkCooldown();
      _delay(30);
      var track = _track(await _step(login, _create, const {'type': 0}));
      checkOwner();
      if (change) {
        track = _track(
          await _step(login, _verify, {'trackId': track, 'password': current}),
        );
        checkOwner();
      }
      final result = await _step(login, _set, {
        'trackId': track,
        'password': password,
        'expectedCapabilities': [change ? 1 : 0],
        if (cleanHint.isNotEmpty) 'hint': cleanHint,
      });
      if (!identical(login, session) || owner != profileId) throw _unknown;
      if (!change &&
          result['enabled'] != true &&
          result['password']?['enabled'] != true) {
        // An empty ACK can mean only that the request was accepted. Read
        // back the setting once, without ever resending the password.
        try {
          if (await readStatus() != AccountPasswordStatus.enabled ||
              !identical(login, session) ||
              owner != profileId) {
            throw _unknown;
          }
        } catch (_) {
          throw _unknown;
        }
      }
      // A successful password operation may be followed by a separate
      // verified email setup. No server cooldown can reach this branch.
      _notBefore = Duration.zero;
    } finally {
      _saving = false;
    }
  }
}
