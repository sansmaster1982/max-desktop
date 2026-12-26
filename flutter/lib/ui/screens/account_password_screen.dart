import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../state/providers.dart';
import 'recovery_email_screen.dart';
import 'usage_guide_screen.dart';

final accountPasswordFlowProvider = Provider<AccountPasswordFlow>(
  (ref) => ref.watch(maxClientProvider).accountPasswordFlow,
);

class AccountPasswordScreen extends ConsumerStatefulWidget {
  const AccountPasswordScreen({super.key, this.maskedPhone});
  final String? maskedPhone;

  @override
  ConsumerState<AccountPasswordScreen> createState() =>
      _AccountPasswordScreenState();
}

class _AccountPasswordScreenState extends ConsumerState<AccountPasswordScreen>
    with WidgetsBindingObserver {
  static const _official = MethodChannel('one.maxim/official_app');
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _hint = TextEditingController();

  late final AccountPasswordFlow _flow;
  late final Object? _login;
  late final int? _owner;
  StreamSubscription<MaxConnectionState>? _connection;
  AccountPasswordStatus? _status;
  bool _manualChange = false;
  bool _creating = false;
  bool _saving = false;
  bool _openingMax = false;
  bool _refreshOnReturn = false;
  String? _error;
  bool _stop = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _flow = ref.read(accountPasswordFlowProvider);
    _login = _flow.session;
    _owner = _flow.profileId;
    _connection = _flow.connectionChanges?.listen((_) {
      if (mounted && !_sameLogin) {
        if (_saving) {
          _clearFields();
        } else {
          _sessionLost();
        }
      }
    });
    _load();
  }

  bool get _sameLogin =>
      identical(_flow.session, _login) && _owner == _flow.profileId;

  void _clearFields() {
    for (final c in [_current, _password, _confirm, _hint]) {
      c.clear();
    }
  }

  void _sessionLost() {
    _clearFields();
    setState(() {
      _stop = true;
      _error = uiText("Подключение изменилось. Откройте раздел заново.");
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connection?.cancel();
    for (final c in [_current, _password, _confirm, _hint]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final status = await _flow.readStatus();
      if (!mounted) return;
      if (!_sameLogin) return _sessionLost();
      setState(() => _status = status);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stop = true;
        _error =
            e is AccountPasswordError
                ? e.message
                : uiText(
                  "Не удалось проверить пароль. Откройте раздел заново.",
                );
      });
    }
  }

  void _backToStatus() {
    if (_saving || _stop) return;
    FocusScope.of(context).unfocus();
    _clearFields();
    setState(() {
      _manualChange = false;
      _creating = false;
      _error = null;
    });
  }

  void _refreshStatus() {
    if (!_sameLogin) return _sessionLost();
    if (_saving || _status == null || _stop) return;
    _refreshOnReturn = false;
    _backToStatus();
    setState(() => _status = null);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _refreshOnReturn) {
      _refreshOnReturn = false;
      if (!_stop && !_creating && !_manualChange) _refreshStatus();
    }
  }

  Future<void> _openMax() async {
    if (_openingMax || _saving || _stop || _creating || _manualChange) return;
    if (!_sameLogin) return _sessionLost();
    setState(() {
      _openingMax = true;
      _refreshOnReturn = true;
      _error = null;
    });
    var opened = false;
    try {
      opened = await _official.invokeMethod<bool>('openOfficialMax') == true;
    } on PlatformException {
      // The manual route remains available if the OS cannot open MAX.
    } on MissingPluginException {
      // Older platform hosts may not have the launcher yet.
    }
    if (!mounted || _stop) return;
    if (!_sameLogin) return _sessionLost();
    setState(() {
      _openingMax = false;
      if (!opened && _refreshOnReturn) {
        _refreshOnReturn = false;
        _error = uiText(
          "Не удалось открыть MAX. Откройте его вручную на телефоне.",
        );
      }
    });
  }

  Future<void> _openEmail(AccountPasswordStatus status) async {
    final login = _login;
    if (_saving || _stop || login == null || !status.canVerify) {
      return;
    }
    if (!_sameLogin ||
        !identical(_flow, ref.read(accountPasswordFlowProvider))) {
      return _sessionLost();
    }
    FocusScope.of(context).unfocus();
    _clearFields();
    _form.currentState?.reset();
    setState(() => _error = null);
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder:
            (_) => RecoveryEmailScreen(
              flow: _flow,
              login: login,
              expected: status,
              maskedPhone: widget.maskedPhone,
            ),
      ),
    );
    if (mounted && !_sameLogin) _sessionLost();
  }

  Future<void> _offerRecoveryEmail() async {
    final open = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Пароль установлен")),
            content: Text(
              uiText(
                "Добавить почту для восстановления доступа? MAX попросит ещё раз ввести пароль и подтвердить адрес кодом из письма.",
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(uiText("Позже")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(uiText("Привязать почту")),
              ),
            ],
          ),
    );
    if (open == true && mounted && _sameLogin) {
      await _openEmail(AccountPasswordStatus.enabled);
    }
  }

  Future<void> _save() async {
    final login = _login;
    final status = _status;
    if (_saving || _stop || status == null || login == null) return;
    if (!_sameLogin) return _sessionLost();
    final ready =
        status.canVerify ? _manualChange : _creating && _flow.canCreate(status);
    if (!ready) return;
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      if (!identical(_flow, ref.read(accountPasswordFlowProvider))) {
        throw AccountPasswordError(
          uiText("Профиль изменился. Откройте раздел заново."),
          stop: true,
        );
      }
      await _flow.save(
        login: login,
        expected: status,
        current: _current.text,
        password: _password.text,
        hint: _hint.text,
      );
      if (!mounted) return;
      _clearFields();
      setState(() => _saving = false);
      if (!status.canVerify) {
        await _offerRecoveryEmail();
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(uiText("Пароль изменён"))));
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      _current.clear();
      setState(() {
        _saving = false;
        _stop = e is! AccountPasswordError || e.stop;
        _error =
            e is AccountPasswordError
                ? e.message
                : uiText("MAX не подтвердил изменение. Запрос не повторяли.");
      });
      if (_stop) {
        _password.clear();
        _confirm.clear();
        _hint.clear();
      }
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool secret = true,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextFormField(
        controller: controller,
        enabled: !_saving,
        validator: validator,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        keyboardType:
            secret ? TextInputType.visiblePassword : TextInputType.text,
        textInputAction: secret ? TextInputAction.next : TextInputAction.done,
        autofillHints: null,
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
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = _status;
    final change = status?.canVerify == true;
    final unreported = status == AccountPasswordStatus.unreported;
    final choosing = !_stop && (_manualChange || _creating);
    final canSet = status != null && _flow.canCreate(status);
    Widget statusHeader(AccountPasswordStatus value) {
      final (label, icon) = switch (value) {
        AccountPasswordStatus.enabled => (
          uiText("Пароль установлен"),
          Icons.lock_outline_rounded,
        ),
        AccountPasswordStatus.disabled ||
        AccountPasswordStatus.noPasswordOption ||
        AccountPasswordStatus.offInProfile => (
          uiText("Пароль не установлен"),
          Icons.lock_open_rounded,
        ),
        AccountPasswordStatus.unreported => (
          uiText("Статус неизвестен"),
          Icons.help_outline_rounded,
        ),
      };
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            Icon(icon, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                liveRegion: true,
                header: true,
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          ],
        ),
      );
    }

    Widget emailAction(AccountPasswordStatus value) => OutlinedButton.icon(
      onPressed: _saving ? null : () => _openEmail(value),
      icon: const Icon(Icons.alternate_email_rounded, size: 19),
      label: Text(
        uiText("Привязать или изменить почту"),
        textAlign: TextAlign.center,
      ),
    );
    return PopScope<bool>(
      canPop: !_saving && !choosing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && choosing && !_saving) _backToStatus();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(uiText("Пароль для входа")),
          actions: [
            IconButton(
              tooltip: uiText("Как изменить пароль"),
              icon: const Icon(Icons.help_outline_rounded),
              onPressed:
                  _saving
                      ? null
                      : () {
                        FocusScope.of(context).unfocus();
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder:
                                (_) =>
                                    const UsageGuideScreen(openPassword: true),
                          ),
                        );
                      },
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Form(
                    key: _form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.maskedPhone != null && !_stop)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              uiText("Аккаунт MAX  {0}", [widget.maskedPhone]),
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        if (!_stop && status != null) statusHeader(status),
                        if (_stop) ...[
                          Text(_error!, style: TextStyle(color: scheme.error)),
                          const SizedBox(height: 12),
                          Text(
                            uiText(
                              "Проверить или изменить пароль можно в приложении MAX → Настройки → Безопасность → Пароль для входа.",
                            ),
                          ),
                        ] else if (status == null)
                          const Center(child: CircularProgressIndicator())
                        else if (unreported && !_manualChange) ...[
                          Text(
                            uiText(
                              "MAX не сообщил, есть ли пароль. Проверьте ещё раз или откройте в MAX «Настройки» → «Безопасность» → «Пароль для входа».",
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: _refreshStatus,
                            icon: const Icon(Icons.refresh_rounded),
                            label: Text(uiText("Проверить ещё раз")),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            onPressed: () {
                              if (!_sameLogin) return _sessionLost();
                              setState(() => _manualChange = true);
                            },
                            child: Text(uiText("У меня есть пароль")),
                          ),
                          const SizedBox(height: 8),
                          emailAction(status),
                        ] else if (change && !_manualChange) ...[
                          Text(
                            uiText(
                              "При входе в MAX на новом устройстве понадобятся код подтверждения и пароль.",
                            ),
                          ),
                          const SizedBox(height: 20),
                          FilledButton(
                            onPressed: () {
                              if (!_sameLogin) return _sessionLost();
                              setState(() => _manualChange = true);
                            },
                            child: Text(uiText("Изменить пароль")),
                          ),
                          const SizedBox(height: 8),
                          emailAction(status),
                        ] else if (!change && !_creating) ...[
                          Text(
                            uiText(
                              "Когда вы установите пароль, здесь можно будет изменить его и привязать почту для восстановления.",
                            ),
                          ),
                          const SizedBox(height: 20),
                          if (canSet)
                            FilledButton(
                              onPressed: () {
                                if (!_sameLogin) return _sessionLost();
                                setState(() => _creating = true);
                              },
                              child: Text(uiText("Установить пароль")),
                            )
                          else ...[
                            Text(
                              _flow.web
                                  ? uiText(
                                    "В веб-сеансе нельзя установить первый пароль. Задайте его в приложении MAX. Выходить из MAXIM не нужно.",
                                  )
                                  : uiText(
                                    "MAXIM не удалось подтвердить, что можно задать первый пароль. Откройте MAX на телефоне.",
                                  ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              uiText(
                                "В MAX выберите «Настройки» → «Безопасность» → «Пароль для входа» → «Установить пароль».",
                              ),
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: _openingMax ? null : _openMax,
                              icon: const Icon(Icons.open_in_new_rounded),
                              label: Text(uiText("Открыть MAX")),
                            ),
                            if (_error != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  _error!,
                                  style: TextStyle(color: scheme.error),
                                ),
                              ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _openingMax ? null : _refreshStatus,
                              icon: const Icon(Icons.refresh_rounded),
                              label: Text(uiText("Проверить ещё раз")),
                            ),
                          ],
                        ] else ...[
                          Text(
                            unreported
                                ? uiText(
                                  "Здесь можно сменить уже установленный пароль. Продолжайте, только если помните его.",
                                )
                                : change
                                ? uiText(
                                  "Чтобы изменить пароль, введите текущий и дважды новый.",
                                )
                                : uiText(
                                  "Придумайте пароль для входа в MAX. Используйте от 6 символов, включая заглавную и строчную латинские буквы, цифру и спецсимвол.",
                                ),
                          ),
                          if (unreported)
                            TextButton(
                              onPressed: _saving ? null : _backToStatus,
                              child: Text(uiText("Вернуться к выбору")),
                            ),
                          if (unreported) ...[
                            const SizedBox(height: 14),
                            emailAction(status),
                          ],
                          if (!change)
                            Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: Text(
                                uiText(
                                  "После установки пароля можно привязать почту для восстановления доступа.",
                                ),
                              ),
                            ),
                          if (change)
                            _field(
                              _current,
                              uiText("Текущий пароль"),
                              validator:
                                  (value) =>
                                      value!.isEmpty
                                          ? uiText("Введите текущий пароль")
                                          : null,
                            ),
                          _field(
                            _password,
                            uiText("Новый пароль"),
                            validator: (value) {
                              final v = value!;
                              if (v.length < 6 ||
                                  !RegExp('[A-Z]').hasMatch(v) ||
                                  !RegExp('[a-z]').hasMatch(v) ||
                                  !RegExp('[0-9]').hasMatch(v) ||
                                  !RegExp(r'[^a-zA-Z0-9\s]').hasMatch(v)) {
                                return uiText(
                                  "Нужно от 6 символов, заглавные и строчные латинские буквы, цифра и спецсимвол",
                                );
                              }
                              if (change && v == _current.text) {
                                return uiText(
                                  "Новый пароль совпадает с текущим",
                                );
                              }
                              return null;
                            },
                          ),
                          _field(
                            _confirm,
                            uiText("Повторите новый пароль"),
                            validator:
                                (v) =>
                                    v != _password.text
                                        ? uiText("Пароли не совпадают")
                                        : null,
                          ),
                          _field(
                            _hint,
                            uiText("Подсказка (необязательно)"),
                            secret: false,
                          ),
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                _error!,
                                style: TextStyle(color: scheme.error),
                              ),
                            ),
                          const SizedBox(height: 24),
                          FilledButton(
                            onPressed: _saving ? null : _save,
                            child: Text(
                              _saving
                                  ? uiText("Ждём подтверждения MAX…")
                                  : change
                                  ? uiText("Изменить пароль")
                                  : uiText("Установить пароль"),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
