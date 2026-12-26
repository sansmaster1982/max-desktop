import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../data/max/models/contact.dart';
import '../../state/contacts_controller.dart';
import '../../state/providers.dart';
import '../widgets/max_avatar.dart';

final accountBlocklistProvider = Provider<AccountBlocklist>(
  (ref) => ref.watch(maxClientProvider).blocklist,
);

class BlockedContactsScreen extends ConsumerStatefulWidget {
  const BlockedContactsScreen({super.key});

  @override
  ConsumerState<BlockedContactsScreen> createState() =>
      _BlockedContactsScreenState();
}

class _BlockedContactsScreenState extends ConsumerState<BlockedContactsScreen> {
  late final MaxClient _client;
  late final int? _owner;
  late final StreamSubscription<MaxConnectionState> _connection;
  Object? _session;
  List<BlockedContact> _list = const [];
  String? _error;
  bool _busy = false;

  bool _current(Object session) =>
      mounted &&
      identical(_client, ref.read(maxClientProvider)) &&
      identical(_session, session) &&
      identical(_client.callSession, session) &&
      _owner == _client.myProfileId;

  @override
  void initState() {
    super.initState();
    _client = ref.read(maxClientProvider);
    _owner = _client.myProfileId;
    _connection = _client.connectionState.listen((_) {
      if (mounted && _session != null && !_current(_session!)) {
        setState(() {
          _list = const [];
          _session = null;
          _busy = false;
          _error = uiText("Подключение изменилось. Обновите список.");
        });
      }
    });
    _load();
  }

  @override
  void dispose() {
    _connection.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    final session = _client.callSession;
    if (session == null ||
        _owner == null ||
        _owner != _client.myProfileId ||
        !identical(_client, ref.read(maxClientProvider))) {
      setState(() {
        _error = uiText("Нет активного подключения к MAX.");
        _list = const [];
      });
      return;
    }
    setState(() {
      _error = null;
      _session = session;
      _busy = true;
    });
    try {
      final list = await ref
          .read(accountBlocklistProvider)
          .listBlockedContacts(session);
      if (_current(session)) setState(() => _list = list);
    } catch (_) {
      if (_current(session)) {
        setState(() {
          _list = const [];
          _error = uiText("Не удалось загрузить чёрный список.");
        });
      }
    } finally {
      if (mounted && identical(_session, session)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _add() async {
    final session = _session;
    if (session == null || !_current(session) || _busy) return;
    final choice = await Navigator.of(context).push<MaxContact>(
      MaterialPageRoute(
        builder:
            (_) => _ChooseContact(
              excluded: {_owner!, for (final entry in _list) entry.id},
              session: session,
            ),
      ),
    );
    if (choice == null || !_current(session)) return;
    await _change(
      choice.id,
      choice.name ?? uiText("Пользователь {0}", [choice.id]),
      true,
    );
  }

  Future<void> _change(int id, String name, bool block) async {
    final session = _session;
    if (session == null || !_current(session) || _busy) return;
    final action = block ? uiText("Заблокировать") : uiText("Разблокировать");
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text('$action $name?'),
            scrollable: true,
            content: Text(
              block
                  ? uiText(
                    "Пользователь не сможет писать вам, звонить и приглашать в чаты.",
                  )
                  : uiText(
                    "Пользователь снова сможет связаться с вами в рамках ваших настроек приватности.",
                  ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
    );
    if (ok != true || !_current(session) || _busy) return;
    setState(() => _busy = true);
    try {
      final list = await ref
          .read(accountBlocklistProvider)
          .setContactBlocked(session, id, blocked: block);
      if (!mounted || !_current(session)) return;
      setState(() => _list = list);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            block
                ? uiText("Пользователь заблокирован")
                : uiText("Пользователь разблокирован"),
          ),
        ),
      );
    } catch (_) {
      if (_current(session)) {
        setState(() {
          _list = const [];
          _error = uiText(
            "MAX не подтвердил изменение. Обновите список, чтобы проверить результат.",
          );
        });
      }
    } finally {
      if (mounted && identical(_session, session)) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final active =
        identical(ref.watch(maxClientProvider), _client) &&
        _owner == _client.myProfileId;
    final allow = active && !_busy && _error == null && _session != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(uiText("Чёрный список")),
        actions: [
          IconButton(
            onPressed: !active || _busy ? null : _load,
            tooltip: uiText("Обновить список"),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child:
            !active
                ? Center(
                  child: Text(
                    uiText("Аккаунт изменился. Откройте раздел заново."),
                  ),
                )
                : _busy
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        TextButton(
                          onPressed: _load,
                          child: Text(uiText("Обновить список")),
                        ),
                      ],
                    ),
                  ),
                )
                : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      ListTile(
                        leading: const Icon(Icons.person_add_alt_1_outlined),
                        title: Text(uiText("Добавить в чёрный список")),
                        iconColor: Theme.of(context).colorScheme.primary,
                        textColor: Theme.of(context).colorScheme.primary,
                        onTap: allow ? _add : null,
                      ),
                      const Divider(height: 1),
                      if (_list.isEmpty)
                        Padding(
                          padding: EdgeInsets.all(32),
                          child: Text(
                            uiText("В чёрном списке пока никого нет"),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      for (final item in _list)
                        ListTile(
                          leading: MaxAvatar(
                            name: item.name,
                            seed: item.id,
                            radius: 21,
                          ),
                          title: Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: uiText("Разблокировать"),
                            icon: const Icon(
                              Icons.remove_circle_outline_rounded,
                            ),
                            onPressed:
                                allow
                                    ? () => _change(item.id, item.name, false)
                                    : null,
                          ),
                        ),
                      if (_list.length == AccountBlocklist.pageSize)
                        Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            uiText("Показаны первые 100 пользователей"),
                          ),
                        ),
                    ],
                  ),
                ),
      ),
    );
  }
}

class _ChooseContact extends ConsumerStatefulWidget {
  const _ChooseContact({required this.excluded, required this.session});
  final Set<int> excluded;
  final Object session;

  @override
  ConsumerState<_ChooseContact> createState() => _ChooseContactState();
}

class _ChooseContactState extends ConsumerState<_ChooseContact> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(maxClientProvider);
    final contacts = ref.watch(contactsListProvider);
    return Scaffold(
      appBar: AppBar(title: Text(uiText("Заблокировать контакт"))),
      body: SafeArea(
        child: StreamBuilder<MaxConnectionState>(
          stream: client.connectionState,
          builder: (context, _) {
            if (!identical(client.callSession, widget.session)) {
              return Center(
                child: Text(
                  uiText("Подключение изменилось. Откройте список заново."),
                ),
              );
            }
            return contacts.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error:
                  (_, _) => Center(
                    child: Text(uiText("Не удалось прочитать контакты")),
                  ),
              data: (all) {
                final choices =
                    filterContacts(all, _query)
                        .where(
                          (entry) =>
                              entry.id > 0 &&
                              !widget.excluded.contains(entry.id),
                        )
                        .toList();
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: TextField(
                        decoration: InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: uiText("Поиск по контактам"),
                        ),
                        onChanged: (value) => setState(() => _query = value),
                      ),
                    ),
                    Expanded(
                      child:
                          choices.isEmpty
                              ? Center(
                                child: Text(uiText("Контактов не найдено")),
                              )
                              : ListView.builder(
                                itemCount: choices.length,
                                itemBuilder: (ctx, index) {
                                  final contact = choices[index];
                                  final name =
                                      contact.name ??
                                      uiText("Пользователь {0}", [contact.id]);
                                  return ListTile(
                                    leading: MaxAvatar(
                                      name: name,
                                      seed: contact.id,
                                      radius: 21,
                                    ),
                                    title: Text(name),
                                    onTap:
                                        () => Navigator.pop(context, contact),
                                  );
                                },
                              ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
