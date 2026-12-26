import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';

class RecoveryEmailScreen extends StatefulWidget {
  const RecoveryEmailScreen({
    super.key,
    required this.flow,
    required this.login,
    required this.expected,
    this.maskedPhone,
  });

  final AccountPasswordFlow flow;
  final Object login;
  final AccountPasswordStatus expected;
  final String? maskedPhone;

  @override
  State<RecoveryEmailScreen> createState() => _RecoveryEmailScreenState();
}

class _RecoveryEmailScreenState extends State<RecoveryEmailScreen> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  final _address = TextEditingController();
  final _code = TextEditingController();
  late final AccountPasswordFlow _flow;
  late final Object _login;
  late final int? _owner;
  StreamSubscription<MaxConnectionState>? _connection;
  RecoveryEmailChallenge? _challenge;
  bool _busy = false;
  bool _stopped = false;
  String? _error;

  bool get _sameLogin =>
      identical(_flow, widget.flow) &&
      identical(_login, widget.login) &&
      identical(_flow.session, _login) &&
      _flow.profileId == _owner;

  @override
  void initState() {
    super.initState();
    _flow = widget.flow;
    _login = widget.login;
    _owner = _flow.profileId;
    if (!_sameLogin) {
      _sessionLost();
    } else if (!widget.expected.canVerify) {
      _stopped = true;
      _error = uiText("Сначала установите пароль для входа в MAX.");
    }
    _connection = _flow.connectionChanges?.listen((_) {
      if (mounted && !_sameLogin) setState(_sessionLost);
    });
  }

  @override
  void didUpdateWidget(covariant RecoveryEmailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameLogin || widget.expected != oldWidget.expected) _sessionLost();
  }

  void _cancel() {
    final active = _challenge;
    _challenge = null;
    if (active != null) _flow.cancelEmail(active);
  }

  void _clear() {
    _password.clear();
    _address.clear();
    _code.clear();
  }

  void _sessionLost() {
    _cancel();
    _clear();
    _stopped = true;
    _busy = false;
    _error = uiText("Подключение изменилось. Откройте раздел заново.");
  }

  @override
  void dispose() {
    _connection?.cancel();
    _cancel();
    for (final field in [_password, _address, _code]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _stopped) return;
    if (!_sameLogin) return setState(_sessionLost);
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final pending = _challenge;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      if (pending == null) {
        final request = _flow.requestEmailCode(
          login: _login,
          expected: widget.expected,
          current: _password.text,
          email: _address.text.trim(),
        );
        _clear();
        final challenge = await request;
        if (!mounted || _stopped || !_sameLogin) {
          _flow.cancelEmail(challenge);
          if (mounted && !_stopped) setState(_sessionLost);
          return;
        }
        setState(() {
          _challenge = challenge;
          _busy = false;
        });
        return;
      }
      final confirmation = _flow.confirmEmail(
        challenge: pending,
        code: _code.text.trim(),
      );
      _code.clear();
      final verified = await confirmation;
      if (!mounted || _stopped) return;
      if (!_sameLogin) return setState(_sessionLost);
      _challenge = null;
      _clear();
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              verified
                  ? uiText("Почта для восстановления подтверждена.")
                  : uiText(
                    "MAX принял код. Проверить привязку почты не удалось. Проверьте адрес в MAX.",
                  ),
            ),
          ),
        );
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted || _stopped) return;
      if (!_sameLogin) return setState(_sessionLost);
      _cancel();
      _clear();
      setState(() {
        _busy = false;
        _stopped = error is! AccountPasswordError || error.stop;
        final reason =
            error is AccountPasswordError
                ? error.message
                : uiText(
                  "Не удалось получить подтверждение MAX. Запрос не повторяли.",
                );
        _error =
            pending != null && !_stopped
                ? uiText("{0} Для новой попытки запросите другое письмо.", [
                  reason,
                ])
                : reason;
      });
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    TextInputType keyboard,
    String? Function(String) check,
  ) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: TextFormField(
      key: ValueKey(label),
      controller: controller,
      enabled: !_busy,
      keyboardType: keyboard,
      obscureText: controller != _address,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autofillHints: null,
      textInputAction:
          controller == _password ? TextInputAction.next : TextInputAction.done,
      validator: (text) => check(text ?? ''),
      decoration: InputDecoration(
        labelText: label,
        errorMaxLines: 3,
        filled: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final confirming = _challenge != null;
    final codeLength = _challenge?.codeLength;
    final phone = widget.maskedPhone;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(uiText("Почта для восстановления"))),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Form(
                  key: _form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_stopped && phone != null && phone.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(uiText("Аккаунт MAX · {0}", [phone])),
                        ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      if (!_stopped) ...[
                        if (confirming) ...[
                          Text(
                            uiText(
                              "Откройте письмо от MAX и введите код. Никому его не сообщайте.",
                            ),
                          ),
                          _field(
                            _code,
                            uiText("Код из письма"),
                            TextInputType.number,
                            (s) {
                              final digits = s.trim();
                              if (codeLength != null &&
                                  digits.length != codeLength) {
                                return uiText(
                                  "Проверьте длину кода. Нужно цифр — {0}.",
                                  [codeLength],
                                );
                              }
                              return RegExp(r'^[0-9]{4,12}$').hasMatch(digits)
                                  ? null
                                  : uiText("Введите цифры из письма");
                            },
                          ),
                        ] else ...[
                          Text(
                            widget.expected == AccountPasswordStatus.unreported
                                ? uiText(
                                  "Статус пароля неизвестен. Указать почту можно, если вы уже задали пароль для входа в MAX.",
                                )
                                : uiText(
                                  "Эта почта поможет восстановить доступ к аккаунту. Введите пароль для входа в MAX и адрес, на который хотите получить код.",
                                ),
                          ),
                          _field(
                            _password,
                            uiText("Текущий пароль"),
                            TextInputType.visiblePassword,
                            (s) =>
                                s.isEmpty
                                    ? uiText("Введите текущий пароль")
                                    : null,
                          ),
                          _field(
                            _address,
                            uiText("Электронная почта"),
                            TextInputType.emailAddress,
                            (s) =>
                                RegExp(
                                      r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                                    ).hasMatch(s.trim())
                                    ? null
                                    : uiText(
                                      "Проверьте адрес электронной почты",
                                    ),
                          ),
                        ],
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: _busy ? null : _submit,
                          child: Text(
                            _busy
                                ? uiText("Ждём ответа MAX…")
                                : confirming
                                ? uiText("Подтвердить почту")
                                : uiText("Получить код"),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
