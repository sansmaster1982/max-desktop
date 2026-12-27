import 'package:flutter/material.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/dark_message.dart';
import '../../data/max/models/chat.dart';
import '../../state/dark_chat.dart';
import 'dark_qr_exchange.dart';
import 'dark_qr_image.dart';
import 'protection_settings.dart';

// Locking access to a chat is distinct from blocking the other person.
({String lock, String unlock}) get _accessLabels => switch (uiLanguage) {
  'en' => (lock: 'Lock', unlock: 'Unlock'),
  'fr' => (lock: 'Verrouiller', unlock: 'Déverrouiller'),
  'uz' => (lock: 'Qulflash', unlock: 'Qulfni ochish'),
  _ => (lock: uiText("Заблокировать"), unlock: uiText("Разблокировать")),
};

String _lockLabel(DarkChat dark) =>
    dark.remembered
        ? uiText("Заблокировать и забыть пароль")
        : _accessLabels.lock;

class DarkChatBar extends StatefulWidget {
  const DarkChatBar({
    super.key,
    required this.dark,
    required this.chat,
    required this.retry,
    this.compact = false,
  });
  final DarkChat dark;
  final MaxChat chat;
  final VoidCallback retry;
  final bool compact;

  @override
  State<DarkChatBar> createState() => _DarkChatBarState();
}

class _DarkChatBarState extends State<DarkChatBar> {
  Object? _resumeAttempt;
  Object? _resumeFailedAt;
  String? _resumeError;

  @override
  void didUpdateWidget(DarkChatBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dark, widget.dark) ||
        oldWidget.chat.id != widget.chat.id) {
      if (_resumeAttempt != null) oldWidget.dark.cancelPendingApproval();
      _resumeAttempt = null;
      _resumeFailedAt = null;
      _resumeError = null;
    }
  }

  @override
  void dispose() {
    if (_resumeAttempt != null) widget.dark.cancelPendingApproval();
    super.dispose();
  }

  Future<void> _resume(DarkChat dark, Object revision) async {
    final attempt = Object();
    setState(() {
      _resumeAttempt = attempt;
      _resumeFailedAt = null;
      _resumeError = null;
    });
    String? error;
    try {
      await dark.resumeEncryption(revision);
    } on DarkResumeCancelled catch (denied) {
      if (mounted &&
          identical(_resumeAttempt, attempt) &&
          dark.current(revision) &&
          dark.canResume &&
          ModalRoute.of(context)?.isCurrent == true) {
        _settings(denied: denied);
      }
    } on DarkChatError catch (e) {
      error = e.message;
    } catch (_) {
      error = uiText("Не удалось применить настройки.");
    } finally {
      // A new account can open a chat with the same numeric ID.
      if (mounted && identical(_resumeAttempt, attempt)) {
        setState(() {
          _resumeAttempt = null;
          if (error != null && dark.current(revision)) {
            _resumeFailedAt = revision;
            _resumeError = error;
          }
        });
      }
    }
  }

  void _settings({
    bool disable = false,
    bool qr = false,
    DarkResumeCancelled? denied,
  }) {
    final dark = widget.dark;
    final chat = widget.chat;
    final revision = dark.revision;
    if ((_resumeAttempt != null && denied == null) ||
        !dark.available ||
        dark.busy) {
      return;
    }
    FocusScope.of(context).unfocus();
    showDialog<void>(
      context: context,
      builder:
          (_) => _Settings(
            dark: dark,
            chat: chat,
            revision: revision,
            disable: disable,
            qr: qr,
            denied: denied,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.compact) return _panel(context);
    return LayoutBuilder(
      builder:
          (context, constraints) =>
              _panel(context, compactWidth: constraints.maxWidth),
    );
  }

  Widget _panel(BuildContext context, {double compactWidth = double.infinity}) {
    final dark = widget.dark;
    final chat = widget.chat;
    final compact = widget.compact;
    // A keyboard can move this bar into a toolbar slot as narrow as 124 dp.
    // Give the lock and switch their own targets before the decorative icon.
    final tight = compactWidth < 180 && dark.unlocked;
    final retry = widget.retry;
    final revision = dark.revision;
    final resuming = _resumeAttempt != null;
    final resumeFailed = dark.canResume && identical(_resumeFailedAt, revision);
    final colors = Theme.of(context).colorScheme;
    final locked = dark.enabled && !dark.unlocked;
    final status =
        dark.failed
            ? uiText("Ошибка настроек. Повторить")
            : !dark.available || resuming
            ? uiText("Проверка настроек…")
            : resumeFailed
            ? _resumeError!
            : locked
            ? uiText("Разблокировать чат")
            : dark.unlocked
            ? uiText("Шифрование включено")
            : uiText("Шифрование выключено");
    final warn = locked || dark.failed || resumeFailed;
    final shortStatus = dark.available && !locked && !resuming && !resumeFailed;
    final largeType =
        MediaQuery.textScalerOf(context).scale(12) > 16 &&
        MediaQuery.sizeOf(context).width < 440;
    final night = colors.brightness == Brightness.dark;
    final accent =
        warn
            ? colors.onErrorContainer
            : dark.unlocked
            ? (night ? const Color(0xff7fe3bf) : const Color(0xff00684b))
            : colors.onSurfaceVariant;
    return Material(
      color:
          warn
              ? colors.errorContainer
              : dark.unlocked
              ? (night ? const Color(0xff15342f) : const Color(0xffe1f8ee))
              : colors.surface,
      child: InkWell(
        onTap:
            resuming
                ? null
                : dark.failed
                ? retry
                : _settings,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal:
                tight
                    ? 0
                    : compact
                    ? 6
                    : 12,
            vertical: compact ? 0 : 3,
          ),
          child: Row(
            children: [
              if (resuming)
                SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                )
              else if (!tight)
                Icon(
                  resumeFailed
                      ? Icons.error_outline
                      : warn
                      ? Icons.lock_outline
                      : dark.unlocked
                      ? Icons.verified_user_outlined
                      : Icons.lock_open_outlined,
                  size: 20,
                  color: accent,
                ),
              if (!tight) const SizedBox(width: 10),
              Expanded(
                child:
                    compact
                        ? Text(
                          shortStatus
                              ? dark.unlocked
                                  ? uiText("С шифрованием")
                                  : uiText("Без шифрования")
                              : status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: accent,
                            fontWeight: FontWeight.w600,
                          ),
                        )
                        : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Dark Message',
                              style: TextStyle(
                                fontSize: 14,
                                color:
                                    dark.unlocked || warn
                                        ? accent
                                        : colors.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              largeType && shortStatus
                                  ? (dark.unlocked
                                      ? uiText("Включено")
                                      : uiText("Выключено"))
                                  : status,
                              semanticsLabel: status,
                              style: TextStyle(color: accent, fontSize: 12),
                            ),
                          ],
                        ),
              ),
              if (dark.available && !compact)
                IconButton(
                  color: accent,
                  tooltip:
                      dark.unlocked
                          ? uiText("Показать QR-код")
                          : uiText("Обмен паролем по QR"),
                  onPressed:
                      dark.busy || resuming ? null : () => _settings(qr: true),
                  icon: Icon(Icons.qr_code_2, size: 22),
                ),
              if (dark.unlocked && !(tight && resuming))
                IconButton(
                  color: accent,
                  tooltip: _lockLabel(dark),
                  icon: const Icon(Icons.lock_outline, size: 20),
                  onPressed: resuming ? null : dark.lock,
                ),
              if (dark.failed)
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: uiText("Повторить"),
                  onPressed: retry,
                )
              else if (!dark.unlocked || compactWidth >= 124)
                Switch(
                  activeTrackColor: const Color(0xff00845f),
                  thumbColor: WidgetStateProperty.resolveWith(
                    (states) =>
                        states.contains(WidgetState.selected)
                            ? Colors.white
                            : null,
                  ),
                  value: dark.enabled,
                  onChanged:
                      dark.available && !resuming
                          ? (value) {
                            if (!mounted ||
                                !identical(widget.dark, dark) ||
                                widget.chat.id != chat.id ||
                                !dark.current(revision) ||
                                dark.busy ||
                                _resumeAttempt != null) {
                              return;
                            }
                            if (value && dark.canResume) {
                              _resume(dark, revision);
                            } else {
                              _settings(disable: dark.unlocked);
                            }
                          }
                          : null,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Settings extends StatefulWidget {
  const _Settings({
    required this.dark,
    required this.chat,
    required this.revision,
    required this.disable,
    required this.qr,
    required this.denied,
  });
  final DarkChat dark;
  final MaxChat chat;
  final Object revision;
  final bool disable;
  final bool qr;
  final DarkResumeCancelled? denied;
  @override
  State<_Settings> createState() => _SettingsState();
}

enum _Page { options, password, disable, resume }

class _SettingsState extends State<_Settings> {
  // Keep an explicit opt-out across dialogs for the same live chat. This
  // stores a flag only, and cannot follow a numeric chat ID to another account.
  static final _optedOut = Expando<bool>();

  bool get _saveByDefault =>
      widget.dark.remembered || _optedOut[widget.dark] != true;

  final _phrase = TextEditingController();
  final _confirm = TextEditingController();
  late Object _revision = widget.revision;
  late _Page _page =
      widget.denied != null
          ? _Page.resume
          : widget.disable
          ? _Page.disable
          : widget.dark.unlocked
          ? _Page.options
          : _Page.password;
  bool _busy = false;
  bool _generated = false;
  bool _visible = false;
  // The options page shows actual storage. Entry and switch-off pages
  // propose the default, and write only when their action is confirmed.
  late bool _remember =
      _page == _Page.options ? widget.dark.remembered : _saveByDefault;
  String? _source;
  int _epoch = 0;
  late String? _error = widget.denied?.message;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _hide);
    if (widget.qr && widget.dark.unlocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.dark.current(_revision)) return;
        _showQr();
      });
    }
  }

  void _clearInput() {
    _phrase.clear();
    _confirm.clear();
    _source = null;
    _generated = _visible = false;
  }

  void _hide() {
    _epoch++;
    if (_page == _Page.resume && _busy) widget.dark.cancelPendingApproval();
    if (mounted) setState(_clearInput);
  }

  @override
  void dispose() {
    if (_busy) widget.dark.cancelPendingApproval();
    _lifecycle.dispose();
    _phrase.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool _valid(int epoch) =>
      mounted &&
      epoch == _epoch &&
      widget.dark.current(_revision) &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> _showQr() async {
    if (_busy || !_valid(_epoch)) return;
    final epoch = _epoch;
    final pin = DarkChatQr.generatePin();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final packet = await widget.dark.exportQr(
        _revision,
        widget.chat.title ?? '',
        pin,
      );
      if (!mounted || !_valid(epoch)) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder:
              (_) => DarkQrDisplay(
                packet: packet,
                pin: pin,
                isCurrent:
                    () =>
                        mounted &&
                        widget.dark.current(_revision) &&
                        widget.dark.unlocked &&
                        epoch == _epoch,
              ),
        ),
      );
    } catch (e) {
      if (_valid(epoch)) {
        setState(
          () =>
              _error =
                  e is FormatException
                      ? e.message
                      : uiText("Не удалось создать QR-код."),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _generate() {
    if (_busy || !_valid(_epoch)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _phrase.text = _confirm.text = DarkChatQr.generatePassword();
      _generated = true;
      _visible = false;
      _source = _error = null;
    });
  }

  Future<void> _scan({bool gallery = false}) async {
    if (_busy || !_valid(_epoch)) return;
    FocusScope.of(context).unfocus();
    String? packet;
    int epoch = _epoch;
    if (gallery || windowsDarkQr) {
      // The OS picker can pause our app. Only the encrypted packet may cross
      // this boundary. Recheck the chat and require the PIN after returning.
      setState(() {
        _busy = true;
        _error = null;
        _visible = false;
      });
      try {
        packet = await pickDarkQrImage();
        epoch = _epoch;
      } catch (e) {
        if (_valid(_epoch)) {
          setState(
            () =>
                _error =
                    e is FormatException
                        ? e.message
                        : uiText("Не удалось прочитать QR-код на фото."),
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    } else {
      packet = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => const DarkQrScanner()),
      );
    }
    if (!mounted || !_valid(epoch) || packet == null) return;
    final encrypted = packet;
    final result = await showDialog<({String name, String phrase})>(
      context: context,
      builder: (_) => DarkQrPin(packet: encrypted),
    );
    if (!mounted || !_valid(epoch) || result == null) return;
    setState(() {
      _visible = _generated = false;
      _phrase.text = result.phrase;
      _confirm.text = result.phrase;
      _source = DarkChatQr.safeTitle(result.name);
      _error = null;
    });
  }

  Future<void> _changeRemembered(bool value) async {
    if (_busy || !_valid(_epoch)) return;
    final dark = widget.dark;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await dark.setRemembered(_revision, value);
      _optedOut[dark] = !value;
      if (mounted) setState(() => _remember = dark.remembered);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = uiText("Не удалось изменить сохранение пароля."),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _rememberOption() => CheckboxListTile(
    value: _remember,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(uiText("Запомнить на этом устройстве")),
    subtitle: Text(
      _remember
          ? uiText(
            "Чат откроется без ввода пароля. Блокировка чата удалит пароль. При выходе из аккаунта можно выбрать, оставить ли его на устройстве.",
          )
          : uiText(
            "Без сохранения пароль понадобится после перезапуска или минуты в фоне.",
          ),
    ),
    onChanged:
        _busy
            ? null
            : (value) {
              if (_page == _Page.options) {
                _changeRemembered(value == true);
              } else {
                setState(() => _remember = value == true);
              }
            },
  );

  Future<void> _pausedPassword({required bool resume}) async {
    if (_busy || !_valid(_epoch)) return;
    final dark = widget.dark;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (resume) {
        await dark.resumeEncryption(_revision);
        _optedOut[dark] = false;
        if (mounted) Navigator.pop(context);
      } else {
        await dark.forgetPaused(_revision);
        _optedOut[dark] = true;
        if (mounted) setState(() => _remember = false);
      }
    } on DarkResumeCancelled catch (denied) {
      if (resume && _valid(_epoch) && dark.canResume) {
        setState(() {
          _clearInput();
          _page = _Page.resume;
          _error = denied.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error =
                  e is DarkChatError
                      ? e.message
                      : uiText("Не удалось применить настройки."),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final dark = widget.dark;
    if (_busy || !_valid(_epoch)) return;
    final resume = _page == _Page.resume;
    final password = _page == _Page.disable ? null : _phrase.text;
    final showGenerated = _generated && password != null;
    final epoch = _epoch;
    if (password != null) {
      if (password.trim().isEmpty) {
        setState(() => _error = uiText("Введите пароль."));
        return;
      }
      if (!resume &&
          (!dark.enabled || dark.unlocked) &&
          password != _confirm.text) {
        setState(() => _error = uiText("Пароли не совпадают."));
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = null;
      if (resume) _clearInput();
    });
    try {
      if (resume) {
        // A fallback verifies the existing password only. It must never
        // enter the setup flow, which can replace a paused chat password.
        await dark.resumeWithPassword(_revision, password!);
        _optedOut[dark] = false;
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
        }
        return;
      }
      await dark.configure(_revision, password, remember: _remember);
      _optedOut[dark] = !_remember;
      if (!mounted) return;
      if (showGenerated &&
          epoch == _epoch &&
          dark.unlocked &&
          ModalRoute.of(context)?.isCurrent == true) {
        _phrase.clear();
        _confirm.clear();
        setState(() {
          _revision = dark.revision;
          _page = _Page.options;
          _generated = _visible = _busy = false;
        });
        await _showQr();
      } else {
        Navigator.pop(context);
      }
    } on DarkResumeCancelled {
      if (mounted) setState(() => _busy = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error =
              e is DarkChatError
                  ? e.message
                  : uiText("Не удалось применить настройки.");
        });
      }
    }
  }

  Widget _field(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      enabled: !_busy,
      obscureText: !_visible,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      onSubmitted: _page == _Page.resume ? (_) => _save() : null,
      onChanged: (_) {
        if (_source != null || _error != null || _generated) {
          setState(() {
            _generated = false;
            _visible = false;
            _source = null;
            _error = null;
          });
        }
      },
      decoration: InputDecoration(
        labelText: label,
        suffixIcon:
            controller == _phrase
                ? IconButton(
                  tooltip:
                      _visible
                          ? uiText("Скрыть пароль")
                          : uiText("Показать пароль"),
                  icon: Icon(
                    _visible ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed:
                      _busy ? null : () => setState(() => _visible = !_visible),
                )
                : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final unlocking = dark.enabled && !dark.unlocked;
    final destructive = _page == _Page.disable;
    final chat = widget.chat;
    final group = chat.isGroup;
    return ListenableBuilder(
      listenable: dark,
      builder: (context, _) {
        if (!dark.current(_revision)) {
          return AlertDialog(
            title: const Text('Dark Message'),
            content: Text(uiText("Настройки изменились. Откройте их снова.")),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(uiText("Закрыть")),
              ),
            ],
          );
        }
        return PopScope(
          canPop: !_busy,
          child: AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 20,
            ),
            title: const Text('Dark Message'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${group ? uiText("Группа") : uiText("Чат")} · ${chat.title ?? chat.id}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 12),
                if (destructive) ...[
                  Text(
                    uiText(
                      "Выключить шифрование? Новые сообщения и файлы будут отправляться открыто. Для старых сообщений понадобится прежний пароль.",
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(uiText("Оставить пароль на этом устройстве")),
                    subtitle: Text(
                      _remember
                          ? dark.protectionBinding == null
                              ? uiText(
                                "Шифрование можно будет включить одним нажатием.",
                              )
                              : uiText(
                                "Для включения шифрования не придётся вводить пароль чата.",
                              )
                          : uiText(
                            "При следующем включении придётся снова ввести пароль.",
                          ),
                    ),
                    value: _remember,
                    onChanged:
                        _busy
                            ? null
                            : (v) => setState(() => _remember = v == true),
                  ),
                ] else if (_page == _Page.resume) ...[
                  _field(_phrase, uiText("Пароль чата")),
                ] else if (_page == _Page.options) ...[
                  Text(
                    uiText("Код сверки  {0}", [dark.fingerprint]),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    uiText(
                      "Сравните код с собеседником по другому каналу связи.",
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _showQr,
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(uiText("Показать QR-код")),
                  ),
                  if (!windowsDarkQr)
                    Text(
                      uiText(
                        "На экране с кодом можно отправить его собеседнику.",
                      ),
                    ),
                  _rememberOption(),
                  if (group)
                    Text(
                      uiText("Если кто-то вышел из группы, смените пароль."),
                    ),
                  TextButton(
                    onPressed:
                        _busy
                            ? null
                            : () => setState(() {
                              _remember = _saveByDefault;
                              _page = _Page.password;
                            }),
                    child: Text(uiText("Сменить пароль")),
                  ),
                  TextButton(
                    onPressed:
                        _busy
                            ? null
                            : () {
                              dark.lock();
                              Navigator.pop(context);
                            },
                    child: Text(_lockLabel(dark)),
                  ),
                  TextButton(
                    onPressed:
                        _busy
                            ? null
                            : () => setState(() {
                              _remember = _saveByDefault;
                              _page = _Page.disable;
                            }),
                    child: Text(uiText("Выключить шифрование")),
                  ),
                ] else ...[
                  if (dark.canResume) ...[
                    FilledButton.icon(
                      onPressed:
                          _busy ? null : () => _pausedPassword(resume: true),
                      icon: const Icon(Icons.lock_outline),
                      label: Text(uiText("Включить с сохранённым паролем")),
                    ),
                    TextButton(
                      onPressed:
                          _busy ? null : () => _pausedPassword(resume: false),
                      child: Text(uiText("Забыть пароль")),
                    ),
                    const Divider(),
                  ],
                  Text(
                    unlocking
                        ? uiText("Введите пароль чата или отсканируйте QR-код.")
                        : dark.unlocked
                        ? uiText(
                          "Для старых сообщений понадобится прежний пароль.",
                        )
                        : uiText(
                          "Задайте общий пароль или получите его от собеседника через QR-код.",
                        ),
                  ),
                  const SizedBox(height: 10),
                  if (!unlocking)
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _generate,
                      icon: const Icon(Icons.key),
                      label: Text(uiText("Создать пароль для QR")),
                    ),
                  if (!windowsDarkQr)
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _scan,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: Text(uiText("Сканировать QR-код")),
                    ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _scan(gallery: true),
                    icon: Icon(
                      windowsDarkQr ? Icons.folder_open : Icons.photo_outlined,
                    ),
                    label: Text(
                      windowsDarkQr
                          ? windowsQrLabels.open
                          : uiText("Открыть QR из галереи"),
                    ),
                  ),
                  if (_generated)
                    Text(
                      uiText(
                        "Сохраните пароль. После подтверждения откроется QR-код.",
                      ),
                    ),
                  if (_source != null)
                    Text(
                      _source!.isEmpty
                          ? uiText("Пароль получен. Проверьте выбранный чат.")
                          : uiText(
                            "Пароль из «{0}». Проверьте выбранный чат.",
                            [_source],
                          ),
                    ),
                  const SizedBox(height: 10),
                  _field(
                    _phrase,
                    unlocking ? uiText("Пароль чата") : uiText("Новый пароль"),
                  ),
                  if (!unlocking) ...[
                    const SizedBox(height: 10),
                    _field(_confirm, uiText("Повторите пароль")),
                    const SizedBox(height: 10),
                  ],
                  _rememberOption(),
                ],
                if (dark.protectionBinding case final binding?
                    when _page != _Page.resume) ...[
                  const Divider(),
                  IgnorePointer(
                    ignoring: _busy,
                    child: DarkResumePreference(binding: binding),
                  ),
                ],
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(),
              ],
            ),
            actions: [
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: Text(
                  _page == _Page.options ? uiText("Готово") : uiText("Отмена"),
                ),
              ),
              if (_page != _Page.options)
                FilledButton(
                  style:
                      destructive
                          ? FilledButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).colorScheme.error,
                          )
                          : null,
                  onPressed: _busy ? null : _save,
                  child: Text(
                    destructive
                        ? _remember
                            ? uiText("Выключить и сохранить пароль")
                            : uiText("Выключить без сохранения")
                        : unlocking
                        ? _accessLabels.unlock
                        : dark.unlocked
                        ? uiText("Сменить пароль")
                        : uiText("Включить"),
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
