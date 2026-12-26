/// Local QA builds only. Never retain the reply, a hash of it, or any
/// arbitrary string, including server messages or numeric error values.
const inspectSmsRefusals = bool.fromEnvironment('MAXIM_SMS_INSPECT');

enum _Hint {
  attempts,
  limit,
  wait,
  temporary,
  unsupported,
  update,
  version,
  app,
  device,
  password,
  twoFactor,
  session,
  verification,
  sms,
  call,
  bot,
  phone,
  country,
  carrier,
  blocked,
  invalid,
  denied,
  unavailable,
  server,
  retry,
  check,
  required,
}

// These are observations, not an explanation or a decision to retry.
// The same reply could mention a condition in a negative sentence.
final class SmsDiagnostic {
  SmsDiagnostic._(
    this._code,
    this._status,
    this._message,
    this._hasMessage,
    this.at, {
    bool? reconnected,
  }) : _reconnected = reconnected;

  final String? _code;
  final Set<_Hint> _status;
  final Set<_Hint> _message;
  final bool _hasMessage;
  final DateTime at;
  final bool? _reconnected;

  // Only the repository knows whether it opened a link before confirmation.
  SmsDiagnostic withReconnect(bool reconnected) => SmsDiagnostic._(
    _code,
    _status,
    _message,
    _hasMessage,
    at,
    reconnected: reconnected,
  );

  bool get hasHints =>
      _code != null || _status.isNotEmpty || _message.isNotEmpty;

  // A local spelling of a symbolic status, never the original string. Only
  // complete, bounded combinations of predefined words can be reconstructed.
  // Do not accept numeric codes, identifiers, free text, or partial matches.
  static String? _symbol(Object? value) {
    if (value is! String ||
        value.length > 64 ||
        !RegExp(r'^[A-Za-z]+(?:[._-][A-Za-z]+){0,5}$').hasMatch(value)) {
      return null;
    }
    const terms = <String>{
      'access',
      'account',
      'active',
      'already',
      'allowed',
      'app',
      'application',
      'attempt',
      'attempts',
      'auth',
      'authorization',
      'available',
      'bad',
      'ban',
      'banned',
      'block',
      'blocked',
      'bot',
      'call',
      'captcha',
      'challenge',
      'check',
      'client',
      'code',
      'confirm',
      'confirmation',
      'country',
      'cred',
      'credentials',
      'data',
      'denied',
      'device',
      'disabled',
      'duplicate',
      'empty',
      'error',
      'exceeded',
      'expired',
      'fail',
      'failed',
      'failure',
      'forbidden',
      'format',
      'found',
      'flood',
      'generic',
      'incorrect',
      'internal',
      'invalid',
      'ip',
      'limit',
      'limited',
      'login',
      'many',
      'missing',
      'mobile',
      'no',
      'not',
      'number',
      'old',
      'operator',
      'outdated',
      'password',
      'perm',
      'permission',
      'phone',
      'profile',
      'rate',
      'region',
      'register',
      'registered',
      'registration',
      'rejected',
      'request',
      'requests',
      'required',
      'restricted',
      'retry',
      'security',
      'send',
      'sending',
      'server',
      'service',
      'session',
      'setup',
      'sms',
      'start',
      'supported',
      'suspended',
      'temporary',
      'temporarily',
      'timeout',
      'too',
      'unavailable',
      'unknown',
      'unsupported',
      'update',
      'upgrade',
      'user',
      'verification',
      'verify',
      'version',
      'wait',
      'wrong',
    };
    final words = value.toLowerCase().split(RegExp(r'[._-]'));
    if (!words.every(terms.contains)) return null;
    return words.map((part) => terms.lookup(part)!).join('.');
  }

  static _Hint? _hint(String word) => switch (word) {
    'attempts' || 'attempt' || 'попыток' || 'попытки' => _Hint.attempts,
    'limit' ||
    'limited' ||
    'flood' ||
    'ratelimit' ||
    'лимит' ||
    'лимита' => _Hint.limit,
    'wait' || 'later' || 'подождите' || 'позже' || 'минут' => _Hint.wait,
    'temporary' || 'temporarily' || 'временно' => _Hint.temporary,
    'unsupported' || 'outdated' || 'устарела' => _Hint.unsupported,
    'update' || 'upgrade' || 'обновите' || 'обновить' => _Hint.update,
    'version' || 'версия' || 'версии' || 'версию' => _Hint.version,
    'app' ||
    'application' ||
    'client' ||
    'приложении' ||
    'приложение' ||
    'приложения' => _Hint.app,
    'device' || 'устройство' || 'устройства' || 'устройстве' => _Hint.device,
    'password' || 'пароль' || 'пароля' || 'паролем' => _Hint.password,
    'session' || 'сессии' || 'сессия' || 'сеанс' => _Hint.session,
    'verify' ||
    'verification' ||
    'подтверждения' ||
    'подтвердите' => _Hint.verification,
    'sms' || 'смс' => _Hint.sms,
    'call' || 'звонок' || 'звонка' => _Hint.call,
    'bot' || 'бот' || 'бота' => _Hint.bot,
    'phone' || 'number' || 'номер' || 'номера' || 'телефона' => _Hint.phone,
    'country' || 'region' || 'стране' || 'страны' => _Hint.country,
    'carrier' || 'operator' || 'оператор' || 'оператора' => _Hint.carrier,
    'blocked' ||
    'block' ||
    'banned' ||
    'заблокирован' ||
    'заблокирована' => _Hint.blocked,
    'invalid' || 'incorrect' || 'некорректный' || 'неверный' => _Hint.invalid,
    'denied' ||
    'forbidden' ||
    'restricted' ||
    'ограничен' ||
    'запрещено' => _Hint.denied,
    'unavailable' ||
    'недоступен' ||
    'недоступно' ||
    'недоступна' => _Hint.unavailable,
    'internal' || 'server' || 'сервера' || 'сервере' => _Hint.server,
    'retry' || 'повторите' || 'попробуйте' => _Hint.retry,
    'check' ||
    'challenge' ||
    'captcha' ||
    'проверка' ||
    'проверку' => _Hint.check,
    'required' || 'нужно' || 'требуется' || 'необходимо' => _Hint.required,
    _ => null,
  };

  static final _twoFactor = RegExp(
    r'(?:^|[^\p{L}\p{N}_])2fa(?![\p{L}\p{N}_])',
    unicode: true,
    caseSensitive: false,
  );

  factory SmsDiagnostic.fromRefusal(Map data) {
    final symbols = <String>{};
    final status = <_Hint>{};
    final message = <_Hint>{};
    var hasMessage = false;
    void scan(Object? input, Set<_Hint> target) {
      if (input is! String || input.isEmpty || input.length > 512) return;
      if (identical(target, message) && _twoFactor.hasMatch(input)) {
        target.add(_Hint.twoFactor);
      }
      for (final word in RegExp(
        r'[a-zа-яё]+',
      ).allMatches(input.toLowerCase())) {
        final hint = _hint(word[0]!);
        if (hint != null) target.add(hint);
      }
    }

    for (final part in [data, data['error'], data['errorData']]) {
      if (part is! Map) continue;
      for (final key in ['error', 'errorCode', 'code', 'type', 'reason']) {
        scan(part[key], status);
        if (key == 'type' && identical(part, data)) continue;
        final word = _symbol(part[key]);
        if (word != null) symbols.add(word);
      }
      for (final key in [
        'localizedMessage',
        'message',
        'description',
        'title',
      ]) {
        final value = part[key];
        if (value is String && value.isNotEmpty) {
          hasMessage = true;
          scan(value, message);
        }
      }
    }
    return SmsDiagnostic._(
      symbols.isEmpty ? null : symbols.take(3).join(' / '),
      status,
      message,
      hasMessage,
      DateTime.now().toUtc(),
    );
  }

  // Only fixed labels in fixed order. No untrusted text, even on QA devices.
  static String _labels(Set<_Hint> terms) =>
      terms.isEmpty
          ? '—'
          : _Hint.values
              .where(terms.contains)
              .map((h) => h == _Hint.twoFactor ? '2fa' : h.name)
              .join(' · ');

  String get _reconnectLine => switch (_reconnected) {
    true => '\nreconnect  yes',
    false => '\nreconnect  no',
    null => '',
  };

  String get summary =>
      '${at.toIso8601String().substring(0, 19).replaceFirst('T', ' ')} UTC\n'
      'status  ${_code ?? _labels(_status)}\n'
      'message  ${_hasMessage ? _labels(_message) : '∅'}$_reconnectLine';
}
