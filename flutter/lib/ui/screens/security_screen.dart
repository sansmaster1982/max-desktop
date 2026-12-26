import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../data/max/privacy_settings.dart';
import '../../state/providers.dart';
import '../widgets/account_card.dart';
import 'account_password_screen.dart';
import 'blocked_contacts_screen.dart';

class SecurityScreen extends ConsumerWidget {
  const SecurityScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(maxClientProvider);
    return SecurityPanel(
      key: ObjectKey(client),
      client: client,
      checkPassword: client.accountPasswordEnabled,
    );
  }
}

const _everyone = 'ALL';
const _contacts = 'CONTACTS';
const _none = 'NOBODY';
Map<Object, String> get _who => <Object, String>{
  _everyone: uiText("Все"),
  _contacts: uiText("Контакты"),
};
Map<String, String> get _filters => <String, String>{
  'SEARCH_BY_PHONE': uiText("Найти меня по номеру"),
  'INCOMING_CALL': uiText("Позвонить"),
  'CHATS_INVITE': uiText("Пригласить в чат"),
  'CONTENT_LEVEL_ACCESS': uiText("Показывать контент"),
};
Map<String, String> get _details => <String, String>{
  'HIDDEN': uiText("Видеть статус «в сети»"),
  'PHONE_NUMBER_PRIVACY': uiText("Видеть мой номер"),
};
Map<String, Map<Object, String>> get _choices => <String, Map<Object, String>>{
  'INCOMING_CALL': _who,
  'CHATS_INVITE': _who,
  'SEARCH_BY_PHONE': _who,
  'PHONE_NUMBER_PRIVACY': {..._who, _none: uiText("Никто")},
  'HIDDEN': {false: uiText("Контакты"), true: uiText("Никто")},
  'CONTENT_LEVEL_ACCESS': {false: uiText("Весь"), true: uiText("Безопасный")},
};

String? _current(Object? value) => switch (value) {
  _everyone => uiText("могут все"),
  _contacts => uiText("могут контакты"),
  _none => uiText("никто"),
  _ => null,
};

String? _valueLabel(String key, Object? value) => switch (key) {
  'HIDDEN' when value is bool =>
    value ? uiText("никто") : uiText("могут контакты"),
  'CONTENT_LEVEL_ACCESS' when value is bool =>
    value ? uiText("безопасный") : uiText("весь"),
  _ => _current(value),
};

class SecurityPanel extends StatefulWidget {
  const SecurityPanel({
    super.key,
    required this.client,
    required this.checkPassword,
  });

  final MaxClient client;
  final Future<bool> Function() checkPassword;

  @override
  State<SecurityPanel> createState() => _SecurityPanelState();
}

class _SecurityPanelState extends State<SecurityPanel> {
  MaxClient get _client => widget.client;
  late final int? _owner;
  late final StreamSubscription<MaxConnectionState> _connectionSub;
  late final StreamSubscription<Map<String, Object>> _privacySub;
  Object? _session;
  bool? _password;
  String? _passwordStatus;
  bool _loadingPassword = false;
  int _statusRead = 0;
  String? _saving;
  final _pending = <String, Object>{};

  bool _valid(Object? session) =>
      mounted &&
      session != null &&
      identical(session, _client.callSession) &&
      _owner != null &&
      _owner == _client.myProfileId &&
      _client.currentState == MaxConnectionState.connected;

  @override
  void initState() {
    super.initState();
    _owner = _client.myProfileId;
    _connectionSub = _client.connectionState.listen((_) => _syncSession());
    _privacySub = _client.privacyChanges.listen((_) {
      if (!mounted) return;
      _syncSession();
      setState(() {
        _pending.removeWhere((k, v) => _client.privacySettings[k] == v);
      });
    });
    _syncSession();
  }

  void _syncSession() {
    if (!mounted) return;
    final next = _owner == _client.myProfileId ? _client.callSession : null;
    if (identical(next, _session)) return;
    setState(() {
      _statusRead++;
      _session = next;
      _loadingPassword = false;
      _password = null;
      _passwordStatus = null;
      _pending.clear();
      _saving = null;
    });
    if (_valid(next)) unawaited(_readPassword());
  }

  Future<void> _readPassword() async {
    final session = _session;
    if (!_valid(session) || _loadingPassword) return;
    final generation = ++_statusRead;
    setState(() => _loadingPassword = true);
    bool? enabled;
    String? status;
    try {
      enabled = await widget.checkPassword();
    } on AccountPasswordError catch (e) {
      status = e.status;
    } catch (_) {
      // Missing or unsupported status is different from a disabled password.
    }
    if (!_valid(session) || generation != _statusRead) return;
    setState(() {
      _password = enabled;
      _passwordStatus = status;
      _loadingPassword = false;
    });
  }

  @override
  void dispose() {
    _connectionSub.cancel();
    _privacySub.cancel();
    super.dispose();
  }

  void _explain(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _passwordScreen() async {
    final session = _session;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder:
            (_) =>
                AccountPasswordScreen(maskedPhone: maskedAccountPhone(_client)),
      ),
    );
    if (_valid(session)) {
      setState(() => _password = null);
      await _readPassword();
    }
  }

  Future<void> _save(
    Map<String, Object> patch,
    Object session,
    Map<String, Object> before, {
    bool restrict = false,
  }) async {
    if (!_valid(session) || _saving != null || patch.isEmpty) return;
    final now = _client.privacySettings;
    if (patch.keys.any(
          (k) => !canUpdatePrivacySetting(now, k) || before[k] != now[k],
        ) ||
        (restrict && _filters.keys.any((k) => before[k] != now[k]))) {
      _explain(uiText("Настройки изменились. Откройте меню ещё раз."));
      return;
    }
    final key = restrict ? 'SAFE_MODE' : patch.keys.single;
    setState(() => _saving = key);
    var confirmed = false;
    try {
      confirmed =
          restrict
              ? await _client.restrictPrivacyToContacts()
              : await _client.updatePrivacySetting(key, patch.values.single);
    } catch (_) {
      // Never expose a raw server response or retry a settings change.
    }
    if (!_valid(session)) return;
    final actual = _client.privacySettings;
    setState(() {
      _saving = null;
      for (final entry in patch.entries) {
        if (entry.value == actual[entry.key]) {
          _pending.remove(entry.key);
        } else {
          _pending[entry.key] = entry.value;
        }
      }
    });
    if (!confirmed || patch.entries.any((e) => actual[e.key] != e.value)) {
      _explain(
        uiText(
          "MAX не подтвердил все изменения. Проверьте настройки перед повтором.",
        ),
      );
    } else if (restrict) {
      _explain(
        uiText("Ограничения применены. Сам безопасный режим не изменён."),
      );
    }
  }

  Future<void> _choose(String key, String title) async {
    final session = _session;
    final before = Map<String, Object>.of(_client.privacySettings);
    if (session == null || !_valid(session) || _saving != null) return;
    if (!canUpdatePrivacySetting(before, key)) {
      _explain(_lockedReason(before, key));
      return;
    }
    final chosen = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder:
          (ctx) => SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    title: Text(
                      title,
                      style: Theme.of(ctx).textTheme.titleLarge,
                    ),
                  ),
                  for (final option in _choices[key]!.entries)
                    ListTile(
                      key: ValueKey('choice-$key-${option.key}'),
                      title: Text(option.value),
                      selected: before[key] == option.key,
                      trailing:
                          before[key] == option.key
                              ? const Icon(Icons.check_rounded)
                              : null,
                      onTap: () => Navigator.pop(ctx, option.key),
                    ),
                ],
              ),
            ),
          ),
    );
    if (chosen == null || chosen == before[key] || !_valid(session)) return;
    await _save({key: chosen}, session, before);
  }

  String _lockedReason(Map<String, Object> v, String key) {
    if (_filters.containsKey(key)) {
      if (v[key] == _none) {
        return uiText(
          "Установлено «Никто». В MAXIM нельзя вернуть этот вариант после смены. Управляйте им в MAX.",
        );
      }
      if (v['FAMILY_PROTECTION'] == 'MANAGEABLE') {
        return uiText("Этим параметром управляет семейная защита.");
      }
      if (v['SAFE_MODE'] == true) {
        return uiText("Параметр закреплён безопасным режимом MAX.");
      }
    }
    return uiText("MAX не передал все данные для изменения этого параметра.");
  }

  Future<void> _information(bool family) async {
    final session = _session;
    if (session == null || !_valid(session) || _saving != null) return;
    final before = Map<String, Object>.of(_client.privacySettings);
    final restrictions = family ? null : privacyRestrictions(before);
    final changes = restrictions ?? const <String, Object>{};
    final apply = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(
              family ? uiText("Семейная защита") : uiText("Безопасный режим"),
            ),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (family)
                  Text(
                    uiText(
                      "Управлять семейной защитой можно в приложении MAX. Откройте «Настройки» → «Безопасность» → «Семейная защита».",
                    ),
                  )
                else ...[
                  Text(
                    uiText(
                      "Включить или выключить сам режим можно в MAX. Откройте «Настройки» → «Безопасность» → «Безопасный режим».",
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (changes.isNotEmpty) ...[
                    Text(
                      uiText(
                        "В MAXIM можно отдельно ограничить доступ. Изменятся только эти настройки профиля на всех устройствах.",
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final entry in changes.entries)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '${_filters[entry.key]} — ${_valueLabel(entry.key, entry.value)}',
                        ),
                      ),
                  ] else if (restrictions != null)
                    Text(uiText("Ограничения уже действуют."))
                  else
                    Text(_lockedReason(before, 'INCOMING_CALL')),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(
                  changes.isEmpty ? uiText("Закрыть") : uiText("Отмена"),
                ),
              ),
              if (changes.isNotEmpty)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(uiText("Ограничить доступ")),
                ),
            ],
          ),
    );
    if (apply == true && _valid(session)) {
      await _save(changes, session, before, restrict: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final background = dark ? const Color(0xff101115) : const Color(0xfff1f3f7);
    final foreground = dark ? const Color(0xff1b1d23) : Colors.white;
    final online = _valid(_session);
    final data = online ? _client.privacySettings : const <String, Object>{};
    final ready = online && _saving == null;
    final status = switch (_password) {
      true => uiText("Установлен"),
      false => uiText("Не установлен"),
      null =>
        _loadingPassword
            ? uiText("Проверяем…")
            : _passwordStatus ?? uiText("Нет данных"),
    };
    final family = switch (data['FAMILY_PROTECTION']) {
      'ADMIN' => uiText("Вы управляете защитой"),
      'MANAGEABLE' => uiText("Управляется семьёй"),
      'OFF' => uiText("Отключена"),
      _ => uiText("Нет данных"),
    };
    final mode = switch (data['SAFE_MODE']) {
      true => uiText("Включён"),
      false => uiText("Выключен"),
      _ => uiText("Нет данных"),
    };

    Widget card(List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: foreground,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (index, child) in children.indexed) ...[
              if (index > 0)
                Divider(
                  height: 1,
                  thickness: 0.5,
                  indent: 16,
                  endIndent: 16,
                  color: colors.outlineVariant.withValues(alpha: .6),
                ),
              child,
            ],
          ],
        ),
      ),
    );
    Widget tile(
      IconData icon,
      String title,
      String hint,
      VoidCallback action, {
      bool busy = false,
    }) => ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
      leading: Icon(icon, size: 26, color: colors.onSurface),
      title: Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        hint,
        style: TextStyle(color: colors.onSurfaceVariant, fontSize: 14),
      ),
      trailing:
          busy
              ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : Icon(
                Icons.chevron_right_rounded,
                color: colors.onSurfaceVariant,
              ),
      onTap: ready && !busy ? action : null,
    );
    Widget field(MapEntry<String, String> entry) {
      final key = entry.key;
      final allowed = canUpdatePrivacySetting(data, key);
      final value =
          _pending.containsKey(key)
              ? uiText("Не подтверждено")
              : _valueLabel(key, data[key]) ?? uiText("Нет данных");
      final saving =
          _saving == key ||
          (_saving == 'SAFE_MODE' && _filters.containsKey(key));
      return Semantics(
        button: true,
        child: InkWell(
          key: ValueKey('privacy-$key'),
          onTap: ready ? () => _choose(key, entry.value) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 3,
                      children: [
                        Text(entry.value, style: const TextStyle(fontSize: 16)),
                        if (saving)
                          const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Text(
                            value,
                            style: TextStyle(
                              fontSize: 14,
                              color:
                                  _pending.containsKey(key)
                                      ? colors.error
                                      : colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    allowed
                        ? Icons.chevron_right_rounded
                        : Icons.info_outline_rounded,
                    color: colors.onSurfaceVariant,
                    size: allowed ? 20 : 17,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        title: Text(uiText("Безопасность")),
        centerTitle: true,
        backgroundColor: background,
        scrolledUnderElevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                if (!online)
                  Padding(
                    padding: const EdgeInsets.only(left: 6, bottom: 16),
                    child: Text(
                      _client.myProfileId != _owner
                          ? uiText(
                            "Профиль изменился. Откройте настройки заново.",
                          )
                          : uiText(
                            "Ждём подключения к MAX. Изменения пока недоступны.",
                          ),
                    ),
                  ),
                card([
                  tile(
                    Icons.key_rounded,
                    uiText("Пароль для входа"),
                    status,
                    _passwordScreen,
                    busy: _loadingPassword,
                  ),
                ]),
                card([
                  tile(
                    Icons.family_restroom_rounded,
                    uiText("Семейная защита"),
                    family,
                    () => _information(true),
                  ),
                ]),
                card([
                  tile(
                    Icons.shield_outlined,
                    uiText("Безопасный режим"),
                    mode,
                    () => _information(false),
                    busy: _saving == 'SAFE_MODE',
                  ),
                  for (final entry in _filters.entries) field(entry),
                ]),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 0, 10),
                  child: Text(
                    uiText("ИНФОРМАЦИЯ"),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: .45,
                    ),
                  ),
                ),
                card([for (final entry in _details.entries) field(entry)]),
                card([
                  tile(
                    Icons.block_rounded,
                    uiText("Чёрный список"),
                    uiText("Заблокированные пользователи"),
                    () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const BlockedContactsScreen(),
                        ),
                      );
                    },
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
