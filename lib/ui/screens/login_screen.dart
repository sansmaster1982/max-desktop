import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/dial_countries.dart';
import '../../core/errors.dart' show AuthIssue;
import '../../core/login_phone.dart';
import '../../core/sms_diagnostic.dart';
import '../../data/repositories/auth_repository.dart';
import '../../state/session_controller.dart';
import 'calls_list_screen.dart';
import 'privacy_policy_screen.dart';
import 'usage_guide_screen.dart';
import '../widgets/account_picker.dart';
import '../widgets/dial_country_picker.dart';
import '../widgets/language_picker.dart';
import '../widgets/qr_login_panel.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

enum _Mode { sms, token }

class _PasswordSetupNotice extends StatelessWidget {
  const _PasswordSetupNotice();

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      color: colors.surfaceContainerLow,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Icon(Icons.shield_outlined, color: colors.primary, size: 32),
            const SizedBox(height: 8),
            Text(
              uiText('MAX просит установить пароль для входа'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              uiText(
                'На телефоне, где вы уже вошли в этот профиль, откройте MAX и выберите «Настройки» → «Безопасность» → «Пароль для входа».',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            Text(
              uiText('Затем вернитесь в MAXIM и войдите снова.'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  // A landscape number pad can leave only 112 logical pixels for the form.
  bool get _inlineAction {
    final media = MediaQuery.of(context);
    return media.viewInsets.bottom > 0 &&
        media.size.width - media.padding.horizontal >= 420 &&
        media.size.height - media.padding.vertical - media.viewInsets.bottom <
            180;
  }

  // Leave space below the caret for the field padding, gap and primary action.
  EdgeInsets get _loginScrollPadding =>
      _inlineAction
          ? const EdgeInsets.fromLTRB(12, 44, 12, 20)
          : EdgeInsets.fromLTRB(
            20,
            12,
            20,
            MediaQuery.textScalerOf(context).scale(14) > 21 ? 118 : 94,
          );

  bool get _largeLabels =>
      _inlineAction ||
      MediaQuery.textScalerOf(context).scale(14) * 20 >
          (MediaQuery.sizeOf(context).width - 48).clamp(0, 416);
  final _phoneCtrl = TextEditingController();
  late DialCountry _country;
  final _phoneFocus = FocusNode();
  bool _pickedCountry = false;
  bool _explicitCode = false;
  String? _localError;
  final _codeCtrl = TextEditingController();
  final _pwCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _errorKey = GlobalKey();
  bool _busy = false;
  bool _openingWeb = false;
  bool _pasting = false;
  bool _pwVisible = false;
  _Mode _mode = _Mode.sms;
  late final AppLifecycleListener _lifecycle;
  SessionController? _qrController;

  @override
  void initState() {
    super.initState();
    _country = countryForRegion(
      WidgetsBinding.instance.platformDispatcher.locale.countryCode,
    );
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        if (!mounted) return;
        final phase = ref.read(sessionProvider).qrPhase;
        if (phase == QrPhase.waiting || phase == QrPhase.preparing) {
          _cancelQr();
        }
        if (phase == QrPhase.password && _pwVisible) {
          setState(() => _pwVisible = false);
        }
      },
      onPause: () {
        if (mounted && ref.read(sessionProvider).qrPhase == QrPhase.password) {
          _cancelQr();
        }
      },
    );
  }

  void _phoneEdited(String input) {
    var number = LoginPhone.parse(input, _country);
    // Keep the old domestic entry path even when Windows defaults to e.g.
    // en-US. Never reinterpret a valid local number or an explicit choice.
    if (!_pickedCountry &&
        !number.fitsNationalPlan &&
        !input.contains('+') &&
        RegExp(r'^[78]\d{10}$').hasMatch(number.national)) {
      number = LoginPhone.parse(input, countryForRegion('RU'));
    }
    if (_localError != null ||
        number.country != _country ||
        _explicitCode != number.hasPrefix) {
      setState(() {
        _localError = null;
        _country = number.country;
        _explicitCode = number.hasPrefix;
      });
    }
    ref.read(sessionProvider.notifier).phoneEdited();
  }

  Future<void> _requestPhoneCode(SessionController ctrl) async {
    final number = LoginPhone.parse(_phoneCtrl.text, _country);
    if (!_phoneCtrl.text.contains('+') && !number.fitsNationalPlan) {
      setState(
        () =>
            _localError =
                number.country.code == '7'
                    ? uiText(
                      'Для номера с кодом +7 укажите 10 цифр после кода страны.',
                    )
                    : uiText('Проверьте страну и номер телефона.'),
      );
      return;
    }
    await ctrl.requestSms(number.full);
  }

  Future<void> _pickCountry() async {
    if (_busy || _pasting) return;
    FocusScope.of(context).unfocus();
    final selected = await showDialog<DialCountry>(
      context: context,
      builder: (_) => DialCountryPicker(selected: _country),
    );
    if (selected == null || !mounted || _busy || _pasting) return;
    _pickedCountry = true;
    final number = LoginPhone.parse(_phoneCtrl.text, _country);
    if (selected != _country) {
      final local =
          number.hasPrefix && number.national.startsWith('+')
              ? ''
              : number.national;
      _phoneCtrl.value = TextEditingValue(
        text: local,
        selection: TextSelection.collapsed(offset: local.length),
      );
      setState(() {
        _country = selected;
        _localError = null;
        _explicitCode = false;
      });
      ref.read(sessionProvider.notifier).phoneEdited();
    }
    _phoneFocus.requestFocus();
  }

  Future<void> _openMaxWeb() async {
    if (_openingWeb ||
        _busy ||
        _pasting ||
        ref.read(sessionProvider).requestIssue != AuthIssue.requestUpdate) {
      return;
    }
    setState(() => _openingWeb = true);
    FocusScope.of(context).unfocus();
    var opened = false;
    try {
      opened =
          defaultTargetPlatform == TargetPlatform.windows
              ? await launchUrl(
                Uri.https('web.max.ru', '/'),
                mode: LaunchMode.externalApplication,
              )
              : await const MethodChannel(
                    'one.maxim/official_app',
                  ).invokeMethod<bool>('openMaxWeb') ==
                  true;
    } on MissingPluginException {
      // An older native host may only support opening the installed MAX app.
    } on PlatformException {
      // Keep the existing account and phone form intact.
    } finally {
      if (mounted) setState(() => _openingWeb = false);
    }
    if (!mounted ||
        opened ||
        ref.read(sessionProvider).requestIssue != AuthIssue.requestUpdate) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(uiText('Откройте web.max.ru в браузере.'))),
    );
  }

  void _openQr() {
    if (_busy || _pasting) return;
    FocusScope.of(context).unfocus();
    _tokenCtrl.clear();
    _pwCtrl.clear();
    _codeCtrl.clear();
    _pwVisible = false;
    _qrController = ref.read(sessionProvider.notifier);
    unawaited(_qrController!.startQr());
  }

  void _cancelQr() {
    FocusScope.of(context).unfocus();
    _pwCtrl.clear();
    _pwVisible = false;
    unawaited(_qrController?.cancelQr());
  }

  // Do not inspect the clipboard when opening the page or switching tabs.
  // A completed paste only fills the field. Sending requires a separate tap.
  Widget _pasteButton(String name, TextEditingController field) {
    if (field == _pwCtrl && _largeLabels) {
      return IconButton(
        key: ValueKey('paste$name'),
        tooltip: uiText("Вставить"),
        icon: const Icon(Icons.content_paste),
        onPressed: _busy || _pasting ? null : () => _paste(field),
      );
    }
    return TextButton(
      key: ValueKey('paste$name'),
      onPressed: _busy || _pasting ? null : () => _paste(field),
      child: Text(uiText("Вставить")),
    );
  }

  Future<void> _paste(TextEditingController field) async {
    if (_busy || _pasting) return;
    final before = field.text;
    final session = ref.read(sessionProvider);
    final mode = _mode;
    setState(() {
      _pasting = true;
      _pwVisible = false;
    });
    String? value;
    try {
      value = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      // Platform errors can contain clipboard contents.
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
    if (!mounted ||
        _busy ||
        mode != _mode ||
        session != ref.read(sessionProvider) ||
        field.text != before ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final text = field == _pwCtrl ? value : value?.trim();
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    String? reason;
    if (text == null || text.isEmpty) {
      reason = uiText(
        "Вставить не удалось. Скопируйте текст и разрешите вставку.",
      );
    } else if (text.length > 65536 ||
        text.contains(RegExp(r'[\x00-\x1F\x7F]'))) {
      reason = uiText(
        "Скопируйте только значение для этого поля одной строкой.",
      );
    } else if (field == _codeCtrl && text.contains(RegExp(r'[^0-9]'))) {
      reason = uiText("Скопируйте только цифры кода.");
    } else if (field == _tokenCtrl && text.contains(RegExp(r'\s'))) {
      reason = uiText("Скопируйте только токен, без пробелов.");
    } else if (field == _phoneCtrl &&
        text.contains(RegExp(r'[^+0-9() .\u00A0\u202F-]'))) {
      reason = uiText("Скопируйте только номер телефона.");
    } else {
      field.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      if (field == _phoneCtrl && text != before) {
        _phoneEdited(text);
      }
      return;
    }
    messenger.showSnackBar(SnackBar(content: Text(reason)));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    final qr = _qrController;
    if (qr != null) scheduleMicrotask(qr.cancelQr);
    _phoneCtrl.dispose();
    _phoneFocus.dispose();
    _codeCtrl.dispose();
    _pwCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() op) async {
    if (_busy || _pasting) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await op();
    } finally {
      if (mounted) {
        final session = ref.read(sessionProvider);
        if (!session.canRetrySmsCode) _codeCtrl.clear();
        _pwCtrl.clear();
        _tokenCtrl.clear();
        setState(() {
          _pwVisible = false;
          _busy = false;
        });
        if (session.status == SessionStatus.signedOut &&
            session.qrPhase == null &&
            session.error != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _busy || ref.read(sessionProvider) != session) {
              return;
            }
            _revealError();
          });
        }
      }
    }
  }

  // The user may have scrolled past the card to reach the submit button.
  void _revealError() {
    final target = _errorKey.currentContext;
    if (target == null || ModalRoute.of(target)?.isCurrent == false) return;
    final card = target.findRenderObject() as RenderBox;
    final viewport =
        Scrollable.of(target).context.findRenderObject() as RenderBox;
    final top = card.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (top >= 0 && top + card.size.height <= viewport.size.height) return;
    unawaited(Scrollable.ensureVisible(target));
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final session = ref.watch(sessionProvider);
    final ctrl = ref.read(sessionProvider.notifier);
    final unsupported =
        _mode == _Mode.sms && session.requestIssue == AuthIssue.requestUpdate;

    if (session.qrPhase != null) {
      return QrLoginPanel(
        session: session,
        cancel: _cancelQr,
        refresh: _openQr,
        passwordForm:
            session.qrPhase == QrPhase.password
                ? _smsForm(session, ctrl)
                : const [],
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _inlineAction ? 640 : 416),
              child: FilledButtonTheme(
                data: FilledButtonThemeData(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    foregroundColor: Colors.white,
                    backgroundColor: const Color(0xFF135FDA),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        Center(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(21),
                            child: Image.asset(
                              'assets/icon/maxim_icon.png',
                              width: 84,
                              height: 84,
                              excludeFromSemantics: true,
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          end: 0,
                          top: 0,
                          child: IconButton(
                            tooltip: uiText('Язык приложения'),
                            icon: const Icon(Icons.language_rounded),
                            onPressed:
                                _busy || _pasting
                                    ? null
                                    : () => pickAppLanguage(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Text(
                      uiText("Вход в MAXIM"),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      uiText("Неофициальный клиент MAX"),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (session.authFlow == AuthState.unauthenticated)
                      SavedAccountsButton(enabled: !_busy && !_pasting),
                    const SizedBox(height: 30),
                    if (session.authFlow == AuthState.unauthenticated) ...[
                      SegmentedButton<_Mode>(
                        segments: [
                          ButtonSegment(
                            value: _Mode.sms,
                            label: Text(uiText("По номеру")),
                          ),
                          ButtonSegment(
                            value: _Mode.token,
                            label: Text(uiText("По токену")),
                          ),
                        ],
                        selected: {_mode},
                        onSelectionChanged:
                            _busy || _pasting
                                ? null
                                : (s) => _run(() async {
                                  await ctrl.resetLogin();
                                  if (mounted) setState(() => _mode = s.first);
                                }),
                      ),
                      const SizedBox(height: 20),
                    ],

                    if (!_busy && session.error != null) ...[
                      Semantics(
                        key: _errorKey,
                        liveRegion: true,
                        child:
                            session.requestIssue == AuthIssue.codeSetupRequired
                                ? const _PasswordSetupNotice()
                                : Card(
                                  color:
                                      Theme.of(
                                        context,
                                      ).colorScheme.errorContainer,
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                      session.error!,
                                      style: TextStyle(
                                        color:
                                            Theme.of(
                                              context,
                                            ).colorScheme.onErrorContainer,
                                      ),
                                    ),
                                  ),
                                ),
                      ),
                      if (session.requestIssue == AuthIssue.codeRejected ||
                          session.requestIssue == AuthIssue.codeNoReason)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                          child: Text(
                            uiText(
                              'Если профиль уже открыт на телефоне, проверьте в MAX «Настройки» → «Безопасность» → «Пароль для входа». Если пароля нет, установите его там.',
                            ),
                            key: const ValueKey('signInPasswordHint'),
                          ),
                        ),
                      if (inspectSmsRefusals && session.smsDiagnostic != null)
                        ExpansionTile(
                          key: ValueKey(session.smsDiagnostic),
                          title: Text(uiText('Сведения об отказе')),
                          childrenPadding: const EdgeInsets.fromLTRB(
                            12,
                            0,
                            12,
                            12,
                          ),
                          expandedCrossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              uiText(
                                'Метки показывают, что упомянуто в ответе MAX. Они не подтверждают причину отказа.',
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              session.smsDiagnostic!.summary,
                              key: const ValueKey('smsDetails'),
                            ),
                          ],
                        ),
                      const SizedBox(height: 16),
                    ],
                    if (session.canRetryRestore)
                      OutlinedButton(
                        onPressed: _busy ? null : () => _run(ctrl.retryRestore),
                        child: Text(
                          uiText("Повторить вход в сохранённый аккаунт"),
                        ),
                      ),

                    if (unsupported)
                      Text(
                        uiText(
                          'Чтобы войти в MAXIM, отсканируйте QR-код с другого телефона, где уже открыт MAX.',
                        ),
                      )
                    else if (_mode == _Mode.token)
                      ..._tokenForm(ctrl)
                    else
                      ..._smsForm(session, ctrl),
                    if (session.authFlow == AuthState.unauthenticated) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        key: const ValueKey('openQrLogin'),
                        onPressed: _busy || _pasting ? null : _openQr,
                        icon: const Icon(Icons.qr_code_2),
                        label: Text(
                          uiText("Войти по QR-коду"),
                          textAlign: TextAlign.center,
                        ),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ],
                    if (unsupported) ...[
                      const SizedBox(height: 18),
                      Text(
                        uiText(
                          'Войти по номеру можно на сайте MAX. Вход на сайте не добавит профиль в MAXIM.',
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        key: const ValueKey('openMaxWeb'),
                        onPressed:
                            _busy || _pasting || _openingWeb
                                ? null
                                : _openMaxWeb,
                        icon: const Icon(Icons.open_in_new),
                        label: Text(uiText('Открыть web.max.ru')),
                      ),
                      TextButton(
                        key: const ValueKey('backToNumber'),
                        onPressed:
                            _busy || _openingWeb ? null : ctrl.phoneEdited,
                        child: Text(uiText('Вернуться к номеру')),
                      ),
                    ],
                    if (_mode == _Mode.sms &&
                        session.authFlow == AuthState.awaiting2fa)
                      TextButton(
                        onPressed:
                            _busy || _pasting
                                ? null
                                : () => _run(ctrl.resetLogin),
                        child: Text(uiText("Изменить номер")),
                      ),
                    if (session.authFlow == AuthState.unauthenticated)
                      TextButton.icon(
                        onPressed:
                            _busy || _pasting
                                ? null
                                : () {
                                  FocusScope.of(context).unfocus();
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => const UsageGuideScreen(),
                                    ),
                                  );
                                },
                        icon: const Icon(Icons.help_outline_rounded, size: 20),
                        label: Text(
                          uiText("Как пользоваться MAXIM"),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    if ((defaultTargetPlatform == TargetPlatform.android ||
                            defaultTargetPlatform == TargetPlatform.iOS) &&
                        session.authFlow == AuthState.unauthenticated)
                      TextButton.icon(
                        key: const ValueKey('loginPrivacy'),
                        onPressed:
                            _busy || _pasting
                                ? null
                                : () => PrivacyPolicyScreen.open(context),
                        icon: const Icon(Icons.privacy_tip_outlined, size: 20),
                        label: Text(
                          uiText("Политика конфиденциальности"),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    if (defaultTargetPlatform == TargetPlatform.iOS &&
                        session.authFlow == AuthState.unauthenticated)
                      TextButton.icon(
                        key: const ValueKey('loginSupport'),
                        onPressed:
                            _busy || _pasting
                                ? null
                                : () => showIosSupport(context),
                        icon: const Icon(Icons.support_agent_rounded, size: 20),
                        label: Text(uiText("Поддержка MAXIM")),
                      ),
                    if (supportsOrdinaryCalls &&
                        session.authFlow == AuthState.unauthenticated &&
                        !_busy) ...[
                      const SizedBox(height: 16),
                      const ModuleCheck(signedIn: false),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Keep the same element tree when the keyboard opens or the phone turns.
  // Replacing a Column with a Row here would discard the active input focus.
  Widget _fieldWithAction(
    Widget field, {
    required String label,
    required String compactLabel,
    required Future<void> Function() submit,
    bool enabled = true,
  }) {
    final inline = _inlineAction;
    final fit = inline ? FlexFit.tight : FlexFit.loose;
    return Flex(
      direction: inline ? Axis.horizontal : Axis.vertical,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          inline ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
      children: [
        Flexible(flex: 2, fit: fit, child: field),
        SizedBox(height: inline ? 0 : 16, width: inline ? 12 : 0),
        Flexible(
          fit: fit,
          child: FilledButton(
            style:
                inline
                    ? FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(48, 52),
                    )
                    : null,
            onPressed:
                _busy || _pasting || !enabled ? null : () => _run(submit),
            child:
                _busy
                    ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : inline
                    ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        compactLabel,
                        textAlign: TextAlign.center,
                        semanticsLabel: label,
                      ),
                    )
                    : Text(label),
          ),
        ),
      ],
    );
  }

  // ─────────────── вход по токену ───────────────
  List<Widget> _tokenForm(SessionController ctrl) {
    return [
      Text(
        uiText(
          "Токен веб-сессии MAX даёт доступ к переписке. Никому его не передавайте.",
        ),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      const SizedBox(height: 16),
      _fieldWithAction(
        TextField(
          key: const ValueKey('webToken'),
          scrollPadding: _loginScrollPadding,
          controller: _tokenCtrl,
          enabled: !_busy,
          obscureText: true,
          enableIMEPersonalizedLearning: false,
          autocorrect: false,
          enableSuggestions: false,
          smartQuotesType: SmartQuotesType.disabled,
          smartDashesType: SmartDashesType.disabled,
          decoration: InputDecoration(
            labelText: uiText("Токен веб-сессии"),
            floatingLabelBehavior:
                _largeLabels ? FloatingLabelBehavior.always : null,
            suffixIcon: _pasteButton('WebToken', _tokenCtrl),
          ),
        ),
        label: uiText("Войти по токену"),
        compactLabel: uiText("Войти"),
        submit: () => ctrl.loginWithToken(_tokenCtrl.text),
      ),
    ];
  }

  // ─────────────── вход по SMS ───────────────
  List<Widget> _smsForm(SessionState session, SessionController ctrl) {
    if (session.authFlow == AuthState.awaitingSms) {
      return [
        if (session.phone != null) Text(session.phone!),
        const SizedBox(height: 8),
        Text(
          uiText(
            "MAX принял запрос. Введите код из SMS или чата «Коды подтверждения» в MAX.",
          ),
        ),
        const SizedBox(height: 8),
        Text(
          uiText(
            "Если MAX предложил подтвердить вход звонком, введите последние 6 цифр номера звонящего. Перезванивать не нужно.",
          ),
          key: const ValueKey('callCodeHelp'),
        ),
        const SizedBox(height: 16),
        _fieldWithAction(
          AutofillGroup(
            onDisposeAction: AutofillContextAction.cancel,
            child: TextField(
              key: const ValueKey('smsCode'),
              scrollPadding: _loginScrollPadding,
              controller: _codeCtrl,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              // Проверяем весь ввод при подтверждении. Фильтр digitsOnly склеивал
              // код с другими числами при вставке сообщения целиком.
              autofillHints: const [AutofillHints.oneTimeCode],
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autofocus: true,
              decoration: InputDecoration(
                labelText: uiText("Код"),
                suffixIcon: _pasteButton('SmsCode', _codeCtrl),
              ),
              onSubmitted:
                  _busy
                      ? null
                      : (_) => _run(() => ctrl.submitSmsCode(_codeCtrl.text)),
            ),
          ),
          label:
              session.canRetrySmsCode
                  ? uiText("Повторить подтверждение")
                  : uiText("Подтвердить"),
          compactLabel:
              session.canRetrySmsCode ? uiText("Повторить") : uiText("Далее"),
          submit: () => ctrl.submitSmsCode(_codeCtrl.text),
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder<int>(
          valueListenable: ctrl.smsWait,
          builder:
              (context, seconds, _) => TextButton(
                key: const ValueKey('resendSms'),
                onPressed:
                    _busy || _pasting || seconds > 0
                        ? null
                        : () => _run(() {
                          _codeCtrl.clear();
                          return ctrl.resendSms();
                        }),
                child: Text(
                  seconds > 0
                      ? uiText(
                        "Подождите ещё {0} с перед следующей попыткой.",
                        [seconds],
                      )
                      : uiText("Запросить код ещё раз"),
                  textAlign: TextAlign.center,
                ),
              ),
        ),
        TextButton(
          key: const ValueKey('editLoginPhone'),
          onPressed: _busy || _pasting ? null : () => _run(ctrl.resetLogin),
          child: Text(uiText('Изменить номер')),
        ),
      ];
    }

    if (session.authFlow == AuthState.awaiting2fa) {
      return [
        Text(uiText("Введите пароль двухфакторной аутентификации MAX.")),
        const SizedBox(height: 16),
        _fieldWithAction(
          TextField(
            key: const ValueKey('password'),
            scrollPadding: _loginScrollPadding,
            controller: _pwCtrl,
            enabled: !_busy,
            obscureText: !_pwVisible,
            // TextInputType.text, а НЕ visiblePassword: на Samsung Keyboard
            // visiblePassword показывает цифровой пад, и буквы в пароль 2FA
            // ввести нельзя. text даёт полную QWERTY; скрытие — через obscureText.
            keyboardType: TextInputType.text,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            smartQuotesType: SmartQuotesType.disabled,
            smartDashesType: SmartDashesType.disabled,
            autocorrect: false,
            autofocus: true,
            decoration: InputDecoration(
              labelText: uiText("Пароль 2FA"),
              floatingLabelBehavior:
                  _largeLabels ? FloatingLabelBehavior.always : null,
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _pasteButton('Password', _pwCtrl),
                  IconButton(
                    tooltip: _pwVisible ? uiText("Скрыть") : uiText("Показать"),
                    icon: Icon(
                      _pwVisible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                    onPressed:
                        _busy || _pasting
                            ? null
                            : () => setState(() => _pwVisible = !_pwVisible),
                  ),
                ],
              ),
            ),
            onSubmitted:
                _busy ? null : (_) => _run(() => ctrl.submit2fa(_pwCtrl.text)),
          ),
          label: uiText("Войти"),
          compactLabel: uiText("Войти"),
          submit: () => ctrl.submit2fa(_pwCtrl.text),
        ),
      ];
    }

    // unauthenticated — ввод телефона
    return [
      Text(
        uiText("Вход по номеру создаёт веб-сеанс MAX."),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      Text(
        uiText(
          "Введите номер без кода страны. Вместо SMS может поступить короткий звонок.",
        ),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      const SizedBox(height: 16),
      Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: const ValueKey('dialCountry'),
          onTap: _busy || _pasting ? null : _pickCountry,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          leading: Icon(
            Icons.public,
            color: Theme.of(context).colorScheme.primary,
          ),
          title: Text(
            _country.name(uiLanguage),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '+${_country.code}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(width: 4),
              const Icon(Icons.expand_more),
            ],
          ),
        ),
      ),
      const SizedBox(height: 10),
      ValueListenableBuilder<int>(
        valueListenable: ctrl.smsWait,
        builder:
            (context, seconds, _) => _fieldWithAction(
              TextField(
                key: const ValueKey('phone'),
                focusNode: _phoneFocus,
                onChanged: _phoneEdited,
                scrollPadding: _loginScrollPadding,
                controller: _phoneCtrl,
                enabled: !_busy,
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumber],
                decoration: InputDecoration(
                  labelText: uiText("Телефон"),
                  errorText: _localError,
                  errorMaxLines: 4,
                  floatingLabelBehavior:
                      _largeLabels ? FloatingLabelBehavior.always : null,
                  prefixText: _explicitCode ? null : '+${_country.code} ',
                  hintText: _country.code == '7' ? '900 000-00-00' : null,
                  suffixIcon: _pasteButton('Phone', _phoneCtrl),
                ),
              ),
              enabled:
                  seconds == 0 &&
                  session.requestIssue != AuthIssue.requestUpdate,
              label:
                  seconds > 0
                      ? uiText(
                        "Подождите ещё {0} с перед следующей попыткой.",
                        [seconds],
                      )
                      : uiText("Получить код"),
              compactLabel: seconds > 0 ? '$seconds' : uiText("Получить\nкод"),
              submit: () => _requestPhoneCode(ctrl),
            ),
      ),
    ];
  }
}
