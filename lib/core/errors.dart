import 'package:maxim_messenger/l10n/strings.dart';

import 'sms_diagnostic.dart';

class MaxError implements Exception {
  final String message;
  const MaxError(this.message);
  @override
  String toString() => 'MaxError: $message';
}

class MaxLoginFailed extends MaxError {
  const MaxLoginFailed(super.message);
  @override
  String toString() => 'MaxLoginFailed: $message';
}

/// Only these local messages may be displayed. Never interpolate a server
/// payload, a phone number, a code or a challenge into a login error.
enum AuthIssue {
  requestRejected(
    'MAX отклонил запрос кода. Причина неизвестна. Попробуйте позже или войдите по QR-коду.',
  ),
  requestNoReason('MAX отклонил запрос без кода ошибки. (SMS-6)'),
  requestConflict(
    'В ответе MAX есть признак ошибки. Запрос кода не подтверждён. (SMS-7)',
  ),
  requestPhone(
    'MAX не принял номер. Проверьте код страны и цифры номера. (SMS-8)',
  ),
  requestCheck(
    'MAX требует дополнительную проверку. Откройте официальное приложение MAX. (SMS-9)',
  ),
  requestUnreadable(
    'MAX отклонил запрос кода. Не удалось прочитать ответ. (SMS-10)',
  ),
  requestPassword(
    'MAX требует пароль для входа. Проверьте его в MAX на телефоне, где открыт этот профиль. Откройте «Настройки» → «Безопасность» → «Пароль для входа». (SMS-11)',
  ),
  requestUpdate(
    'MAX отклонил запрос кода. Вход по номеру в этой версии клиента не поддерживается. (SMS-12)',
  ),
  requestIncomplete(
    'Не удалось прочитать ответ на запрос кода. Подождите перед новой попыткой.',
  ),
  codeRejected(
    'MAX принял запрос, но отклонил вход при проверке кода. Причина неизвестна. (SMS-1)',
  ),
  codeSetupRequired(
    'MAX просит установить пароль для входа. На телефоне, где открыт этот профиль, выберите «Настройки» → «Безопасность» → «Пароль для входа». (SMS-13)',
  ),
  codeNoReason(
    'MAX отклонил подтверждение без указания причины. Попробуйте позже. (SMS-2)',
  ),
  codeConflict(
    'В ответе на код есть признак ошибки. Вход остановлен. Попробуйте позже. (SMS-3)',
  ),
  codeCredentials(
    'MAX не принял данные входа. Подождите и начните вход заново. (SMS-4)',
  ),
  codeRequestExpired(
    'Запрос на вход устарел. Начните вход заново и запросите новый код.',
  ),
  codeExpired('Срок действия кода истёк. Запросите новый код.'),
  codeIncorrect('Код не подошёл. Запросите новый код и введите его.'),
  codeIncomplete(
    'Не удалось прочитать ответ MAX после ввода кода. Код повторно не отправлен.',
  ),
  passwordIncomplete(
    'MAX запросил пароль, но данные для подтверждения неполные. Начните вход заново.',
  ),
  passwordRejected(
    'MAX отклонил подтверждение паролем. Проверьте пароль двухфакторной защиты.',
  ),
  passwordResultIncomplete(
    'Не удалось прочитать ответ MAX после ввода пароля. Начните вход заново.',
  ),
  loginRejected(
    'MAX отклонил открытие сессии после подтверждения. Попробуйте позже.',
  ),
  rateLimited('MAX ограничил число попыток. Подождите перед повторным входом.'),
  registrationRequired(
    'Для этого номера MAX запросил регистрацию. Завершите её в официальном приложении.',
  );

  const AuthIssue(this._description);
  final String _description;
  String get description => uiText(_description);
}

final class MaxAuthFailure implements MaxLoginFailed {
  const MaxAuthFailure(this.issue, {this.retryIn, this.smsDiagnostic});
  final AuthIssue issue;
  final Duration? retryIn;
  final SmsDiagnostic? smsDiagnostic;

  @override
  String get message => issue.description;

  @override
  String toString() => 'MaxAuthFailure(${issue.name})';
}

class MaxNotConnected extends MaxError {
  const MaxNotConnected(super.message);
  @override
  String toString() => 'MaxNotConnected: $message';
}

class MaxTimeout extends MaxError {
  const MaxTimeout(super.message);
  @override
  String toString() => 'MaxTimeout: $message';
}

/// A matched negative reply to the call ticket request. Its payload is private.
final class CallTicketRejected extends MaxError {
  const CallTicketRejected()
    : super('MAX отклонил запрос разрешения на звонки.');
}

/// Бизнес-отказ сервера (cmd=3). [reason] — код из payload
/// ({error, message, localizedMessage}). Повтор помогает ТОЛЬКО если причина
/// транзиентная; постоянные коды (whitelist) повторять нельзя — иначе вечный
/// долбёж сервера (а это бан-сигнал).
class MaxRejected extends MaxError {
  final int cmd;
  final String? reason;
  const MaxRejected(super.message, this.cmd, {this.reason});

  /// Постоянные отказы: получатель/чат не существует/заблокирован. Только их
  /// дропаем. Всё прочее (throttle, flood-wait, временная недоступность)
  /// считаем транзиентным и повторяем. Незнакомый код ⇒ НЕ permanent ⇒ повтор
  /// (безопаснее потери сообщения).
  bool get isPermanent => const {
    'user.not.found',
    'chat.not.found',
    'recipient.not.found',
    'user.blocked',
    // Ошибка валидации payload (например пустой текст): повтор того же
    // тела не поможет, а сервер на него РВЁТ соединение → бесконечная петля.
    'proto.payload',
  }.contains(reason);

  @override
  String toString() => 'MaxRejected(cmd=$cmd, reason=$reason): $message';
}
