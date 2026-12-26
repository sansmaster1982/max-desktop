import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/errors.dart';
import '../../data/max/models/contact.dart';
import '../../data/repositories/contacts_repository.dart';
import '../../state/contacts_controller.dart';
import '../../state/providers.dart';
import '../widgets/max_avatar.dart';
import '../widgets/phonebook_lookup.dart';
import 'contact_chat.dart';
import 'contact_dialogs.dart';

bool get _supportsPhonebook =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

class ContactsScreen extends ConsumerStatefulWidget {
  const ContactsScreen({
    super.key,
    this.initialQuery = '',
    this.searchOnOpen = false,
  });
  final String initialQuery;
  final bool searchOnOpen;

  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen> {
  late bool _showSearch = widget.initialQuery.isNotEmpty;
  bool _lookingUp = false;
  bool _confirming = false;
  bool _saving = false;
  int _generation = 0;
  List<MaxContact>? _remote;
  String? _lookupError;
  String? _localName;
  late final _searchCtrl = TextEditingController(text: widget.initialQuery);
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void initState() {
    super.initState();
    if (widget.searchOnOpen && widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || _generation != 0) return;
        final people = await ref
            .read(contactsListProvider.future)
            .onError((_, __) => <MaxContact>[]);
        if (!mounted ||
            _generation != 0 ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        await _searchMax(people);
      });
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filterChanged() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _generation++;
      _lookingUp = false;
      _remote = null;
      _lookupError = null;
      _localName = null;
    });
  }

  void _selectLocal(String name, String number) {
    _searchCtrl.value = TextEditingValue(
      text: number,
      selection: TextSelection.collapsed(offset: number.length),
    );
    _filterChanged();
    _localName = name.isEmpty ? null : name;
  }

  void _toggleSearch() {
    if (_showSearch &&
        widget.initialQuery.isNotEmpty &&
        Navigator.canPop(context)) {
      Navigator.of(context).pop();
      return;
    }
    _showSearch = !_showSearch;
    if (!_showSearch) _searchCtrl.clear();
    _filterChanged();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final async = ref.watch(contactsListProvider);
    final query = _searchCtrl.text;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        automaticallyImplyLeading: !_showSearch,
        title:
            _showSearch
                ? TextField(
                  controller: _searchCtrl,
                  autofocus: query.isEmpty,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: uiText("Имя, фамилия, телефон"),
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon:
                        _searchCtrl.text.isEmpty
                            ? null
                            : IconButton(
                              tooltip: uiText("Очистить поиск"),
                              icon: const Icon(Icons.cancel_rounded, size: 19),
                              onPressed: () {
                                _searchCtrl.clear();
                                _filterChanged();
                              },
                            ),
                  ),
                  onChanged: (_) => _filterChanged(),
                  onSubmitted: (value) {
                    if (contactPhone(value) != null ||
                        isPeopleQuery(value) &&
                            filterContacts(
                              async.valueOrNull ?? const [],
                              value,
                            ).isEmpty) {
                      _searchMax(async.valueOrNull ?? const []);
                    }
                  },
                )
                : Text(uiText("Контакты")),
        actions: [
          if (_showSearch)
            TextButton(onPressed: _toggleSearch, child: Text(uiText("Отмена")))
          else ...[
            MaxAction(
              tooltip: uiText("Поиск"),
              icon: Icons.search_rounded,
              onPressed: _toggleSearch,
            ),
            MaxAction(
              tooltip: uiText("Добавить контакт"),
              icon: Icons.add_rounded,
              primary: true,
              onPressed: _addContact,
            ),
            const SizedBox(width: 4),
          ],
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (_, __) => Center(
              child: TextButton(
                onPressed: () => ref.invalidate(contactsListProvider),
                child: Text(uiText("Загрузить контакты ещё раз")),
              ),
            ),
        data: (all) {
          // The contacts tab and the new-chat route can be open together.
          final items = filterContacts(all, query);
          if (query.trim().isNotEmpty) {
            return _SearchResults(
              query: query,
              matches: items,
              remote: _remote,
              controller: _scroll,
              busy: _lookingUp,
              saving: _saving,
              error: _lookupError,
              localName: _localName,
              onPick: _selectLocal,
              onTap: _openChat,
              onSave: _addToMax,
              onLookup: () => _searchMax(all),
              onNumber: _showAddDialog,
            );
          }
          if (items.isEmpty) {
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      uiText("Нет контактов"),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _addContact,
                      icon: const Icon(Icons.person_add_alt),
                      label: Text(uiText("Добавить контакт")),
                    ),
                    if (!_showSearch)
                      TextButton.icon(
                        onPressed: _toggleSearch,
                        icon: const Icon(Icons.search),
                        label: Text(uiText("Найти человека в MAX")),
                      ),
                  ],
                ),
              ),
            );
          }
          return _GroupedContactsList(
            items: items,
            controller: _scroll,
            onTap: _openChat,
            onDelete: _confirmDelete,
          );
        },
      ),
    );
  }

  Future<void> _addContact() async {
    if (_saving) return;
    final action = await chooseContactAction(
      context,
      phonebook: _supportsPhonebook,
    );
    if (!mounted) return;
    switch (action) {
      case ContactAction.create:
        await _addToMax(null);
      case ContactAction.find:
        await _showAddDialog();
      case ContactAction.search:
        if (!_showSearch) _toggleSearch();
      case ContactAction.device:
        await createPhoneContact(context);
      case ContactAction.importBook:
        await _runImport();
      case null:
        return;
    }
  }

  Future<void> _openChat(MaxContact c) => openContactChat(context, ref, c);

  Future<void> _confirmDelete(MaxContact c) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Убрать контакт из MAXIM?")),
            content: Text(
              uiText(
                "Контакт {0} останется в MAX, если он там сохранён. При следующем входе он может появиться снова.",
                [_nameOf(c)],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(uiText("Удалить")),
              ),
            ],
          ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(contactsListProvider.notifier).removeContact(c.id);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(uiText("Контакт убран из MAXIM"))),
      );
    } catch (_) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(uiText("Не удалось удалить контакт."))),
      );
    }
  }

  Future<void> _runImport() async {
    final messenger = ScaffoldMessenger.of(context);

    // Массовый резолв номеров — поведенческий бан-сигнал MAX. Предупреждаем
    // и берём явное согласие, прежде чем перечислять справочник.
    final proceed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Импорт контактов")),
            content: Text(
              uiText(
                "MAX считает массовую проверку номеров подозрительной и может заблокировать номер. Чтобы снизить риск, проверю не больше {0} номеров, по одному раз в ~1.5 секунды. Это займёт около минуты. Продолжить?",
                [ContactsRepository.bulkLookupCap],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(uiText("Продолжить")),
              ),
            ],
          ),
    );
    if (proceed != true || !mounted) return;

    final progressNotifier = ValueNotifier<ImportProgress>(
      ImportProgress.idle.copyWith(running: true),
    );
    var dismissed = false;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          title: Text(uiText("Импорт контактов")),
          content: ValueListenableBuilder<ImportProgress>(
            valueListenable: progressNotifier,
            builder: (_, p, __) {
              final value =
                  (p.total > 0) ? (p.done / p.total).clamp(0.0, 1.0) : null;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(value: value),
                  const SizedBox(height: 12),
                  Text(
                    p.total == 0
                        ? uiText("Чтение адресной книги...")
                        : uiText("Проверка: {0} из {1}", [p.done, p.total]),
                    textAlign: TextAlign.center,
                  ),
                ],
              );
            },
          ),
        );
      },
    ).then((_) => dismissed = true);

    try {
      final result = await ref
          .read(contactsListProvider.notifier)
          .importFromAddressBook(onProgress: (p) => progressNotifier.value = p);
      if (!mounted) return;
      if (!dismissed) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      final msg = StringBuffer(
        uiText("Найдено в MAX: {0} из {1}", [result.found, result.checked]),
      );
      if (result.skipped > 0) {
        msg.write(uiText(". Пропущено сверх лимита: {0}", [result.skipped]));
      }
      messenger.showSnackBar(SnackBar(content: Text(msg.toString())));
    } catch (_) {
      if (!mounted) return;
      if (!dismissed) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            uiText(
              "Не удалось импортировать контакты. Проверьте доступ к адресной книге и подключение.",
            ),
          ),
        ),
      );
    } finally {
      progressNotifier.dispose();
    }
  }

  Future<void> _showAddDialog() async {
    final initial = contactPhoneDraft(_searchCtrl.text);
    var phone = initial;
    final result = await showDialog<String>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, refresh) {
              final valid = contactPhone(phone) != null;
              return AlertDialog(
                title: Text(uiText("Найти по номеру")),
                scrollable: true,
                content: TextFormField(
                  initialValue: initial,
                  autofocus: true,
                  keyboardType: TextInputType.phone,
                  textInputAction: TextInputAction.search,
                  onChanged: (value) => refresh(() => phone = value),
                  onFieldSubmitted: (value) {
                    if (contactPhone(value) != null) {
                      Navigator.of(ctx).pop(value.trim());
                    }
                  },
                  decoration: InputDecoration(
                    hintText: '+7 (___) ___-__-__',
                    labelText: uiText("Телефон"),
                    helperText: uiText("Полный номер с +7 или 8"),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(uiText("Отмена")),
                  ),
                  FilledButton(
                    onPressed:
                        valid
                            ? () => Navigator.of(ctx).pop(phone.trim())
                            : null,
                    child: Text(uiText("Найти")),
                  ),
                ],
              );
            },
          ),
    );
    if (result == null || result.isEmpty || !mounted) return;
    _showSearch = true;
    _searchCtrl.text = result;
    _filterChanged();
    await _searchMax(ref.read(contactsListProvider).valueOrNull ?? const []);
  }

  Future<void> _searchMax(List<MaxContact> all) async {
    if (_lookingUp || _saving) return;
    final query = _searchCtrl.text.trim();
    final phone = contactPhone(query);
    if (phone == null && !isPeopleQuery(query)) return;
    FocusScope.of(context).unfocus();
    if (phone != null && filterContacts(all, query).isNotEmpty) return;
    final generation = ++_generation;
    setState(() {
      _lookingUp = true;
      _remote = null;
      _lookupError = null;
    });
    bool current() =>
        mounted &&
        _generation == generation &&
        ModalRoute.of(context)?.isCurrent == true &&
        TickerMode.of(context);
    try {
      final repo = await ref.read(contactsRepositoryProvider.future);
      if (!current()) return;
      if (phone != null) {
        final found = await repo.findByPhone(phone);
        if (!current()) return;
        _remote = [found];
        await ref.read(contactsListProvider.notifier).refresh();
      } else {
        final results = await repo.searchPeople(query);
        if (!current()) return;
        setState(() => _remote = results);
      }
    } catch (e) {
      if (!current()) return;
      setState(() => _lookupError = _failure(e, byName: phone == null));
    } finally {
      if (mounted && _generation == generation) {
        setState(() => _lookingUp = false);
      }
    }
  }

  String _failure(Object error, {bool byName = false, bool saving = false}) {
    final code = error is MaxError ? error.message.toLowerCase() : '';
    if (error is ContactWriteUnconfirmed) {
      return uiText(
        "MAX не подтвердил сохранение. Проверьте контакты перед повторной попыткой.",
      );
    }
    if (code.contains('error.add.self')) return uiText("Это ваш номер.");
    if (byName) {
      return uiText("Поиск людей в MAX сейчас недоступен. Попробуйте позже.");
    }
    if (error is FormatException || code.contains('invalid-phone')) {
      return uiText("Введите полный номер телефона с кодом страны.");
    }
    if (code.contains('не найден') ||
        code.contains('not.found') ||
        code.contains('not found')) {
      return uiText(
        "MAX не нашёл контакт. Проверьте номер. Поиск по нему может быть ограничен настройками приватности.",
      );
    }
    if (saving) {
      return uiText(
        "Не удалось добавить контакт в MAX. Проверьте подключение и данные контакта.",
      );
    }
    return uiText(
      "Не удалось подтвердить контакт. Проверьте номер и подключение.",
    );
  }

  Future<void> _addToMax(MaxContact? person) async {
    if (_confirming || _saving || _lookingUp || person?.savedInMax == true) {
      return;
    }
    final generation = _generation;
    final messenger = ScaffoldMessenger.of(context);
    _confirming = true;
    try {
      final repo = await ref.read(contactsRepositoryProvider.future);
      if (!mounted ||
          generation != _generation ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final details = await confirmContact(
        context,
        person: person,
        initialPhone: contactPhoneDraft(_searchCtrl.text),
      );
      if (details == null ||
          !mounted ||
          _generation != generation ||
          ModalRoute.of(context)?.isCurrent != true ||
          !identical(ref.read(contactsRepositoryProvider).valueOrNull, repo)) {
        return;
      }
      setState(() => _saving = true);
      final contact =
          person != null
              ? await repo.addContact(person.id)
              : await repo.createContact(
                phone: details.phone,
                firstName: details.firstName,
                lastName: details.lastName,
              );
      if (!mounted ||
          !identical(ref.read(contactsRepositoryProvider).valueOrNull, repo)) {
        return;
      }
      await ref.read(contactsListProvider.notifier).refresh();
      if (!mounted ||
          generation != _generation ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (person == null) {
        _showSearch = true;
        _searchCtrl.text = details.phone;
        _filterChanged();
        _remote = [contact];
      } else {
        _remote = [
          contact,
          ...?_remote?.where((item) => item.id != contact.id),
        ];
      }
      messenger.showSnackBar(
        SnackBar(content: Text(uiText("Контакт сохранён в MAX"))),
      );
    } catch (error) {
      if (mounted &&
          generation == _generation &&
          ModalRoute.of(context)?.isCurrent == true) {
        messenger.showSnackBar(
          SnackBar(content: Text(_failure(error, saving: true))),
        );
      }
    } finally {
      _confirming = false;
      if (mounted && _saving) setState(() => _saving = false);
    }
  }
}

class _SearchResults extends StatelessWidget {
  const _SearchResults({
    required this.query,
    required this.matches,
    required this.remote,
    required this.controller,
    required this.busy,
    required this.saving,
    required this.error,
    required this.localName,
    required this.onPick,
    required this.onTap,
    required this.onSave,
    required this.onLookup,
    required this.onNumber,
  });
  final String query;
  final List<MaxContact> matches;
  final List<MaxContact>? remote;
  final ScrollController controller;
  final bool busy, saving;
  final String? error, localName;
  final void Function(String, String) onPick;
  final ValueChanged<MaxContact> onTap, onSave;
  final VoidCallback onLookup, onNumber;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final phone = contactPhone(query);
    final byName = phone == null && isPeopleQuery(query);
    final exact = phone != null && matches.isNotEmpty;
    final loaded = remote;
    final remoteIds = {for (final c in loaded ?? const <MaxContact>[]) c.id};
    final saved = {
      for (final c in matches)
        if (c.savedInMax) c.id: c,
    };
    final local = matches.where((c) => !remoteIds.contains(c.id)).toList();
    Widget label(String title) => Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
        child: Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
    Widget row(MaxContact c) {
      final title = _nameOf(c);
      return ListTile(
        key: ValueKey('person-${c.id}'),
        leading: MaxAvatar(name: title, url: c.avatarUrl, seed: c.id),
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: c.phone != null && c.phone != title ? Text(c.phone!) : null,
        onTap: () => onTap(c),
        trailing:
            c.savedInMax
                ? null
                : IconButton(
                  tooltip: uiText("Добавить в MAX"),
                  icon: Icon(
                    Icons.person_add_alt_1_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  onPressed: saving || busy ? null : () => onSave(c),
                ),
      );
    }

    return CustomScrollView(
      controller: controller,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (localName != null)
                  Text(
                    uiText("В телефоне · {0}", [localName]),
                    textAlign: TextAlign.center,
                  ),
                if (phone != null &&
                    !exact &&
                    loaded == null &&
                    !busy &&
                    error == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      uiText("Проверить номер {0} в MAX?", [phone]),
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (!exact && (phone != null || byName) && loaded == null)
                  FilledButton.icon(
                    onPressed: busy || saving ? null : onLookup,
                    icon: const Icon(Icons.search),
                    label: Text(
                      busy
                          ? uiText("Поиск в MAX…")
                          : byName
                          ? uiText("Найти человека в MAX")
                          : uiText("Найти в MAX"),
                    ),
                  )
                else if (!byName && phone == null && local.isEmpty)
                  FilledButton.icon(
                    onPressed: onNumber,
                    icon: const Icon(Icons.person_add_alt),
                    label: Text(uiText("Добавить по номеру")),
                  ),
                if (error != null || (loaded?.isEmpty == true && local.isEmpty))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      error ??
                          uiText(
                            "В MAX совпадений нет. Попробуйте полный номер телефона.",
                          ),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color:
                            error == null
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.error,
                      ),
                    ),
                  ),
                // MAX can omit people already in the account's contacts.
                // Keep those people actionable without a false "no matches".
                if (byName && loaded?.isEmpty == true)
                  OutlinedButton.icon(
                    onPressed: saving ? null : onNumber,
                    icon: const Icon(Icons.dialpad_outlined),
                    label: Text(uiText("Найти по номеру")),
                  ),
                if (_supportsPhonebook &&
                    byName &&
                    (loaded != null || error != null))
                  PhonebookMatches(
                    key: ValueKey(query),
                    query: query,
                    onPick: onPick,
                    knownPhones: {
                      for (final p in matches)
                        if (contactPhone(p.phone ?? '')
                            case final String number)
                          number,
                    },
                  )
                else if (_supportsPhonebook &&
                    !busy &&
                    (byName || phone != null))
                  PhonebookLookup(
                    key: ValueKey(query),
                    query: query,
                    onPick: onPick,
                  ),
                if (saving) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        if (loaded != null && loaded.isNotEmpty) ...[
          SliverToBoxAdapter(child: label(uiText("Люди в MAX"))),
          SliverList.builder(
            itemCount: loaded.length,
            itemBuilder: (_, i) => row(saved[loaded[i].id] ?? loaded[i]),
          ),
        ],
        if (local.isNotEmpty) ...[
          SliverToBoxAdapter(child: label(uiText("Контакты"))),
          SliverList.builder(
            itemCount: local.length,
            itemBuilder: (_, i) => row(local[i]),
          ),
        ] else if (loaded == null && error == null && !busy)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                uiText("Нет совпадений в контактах MAXIM"),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

String _nameOf(MaxContact c) {
  final name = c.name?.trim() ?? '';
  if (name.isNotEmpty) return name;
  final phone = c.phone?.trim() ?? '';
  return phone.isEmpty ? uiText("Контакт {0}", [c.id]) : phone;
}

String _sortName(MaxContact c) =>
    (c.name ?? '').trim().toUpperCase().replaceAll('Ё', 'Е');

const _alphabet = 'АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯABCDEFGHIJKLMNOPQRSTUVWXYZ#';

class _GroupedContactsList extends StatelessWidget {
  const _GroupedContactsList({
    required this.items,
    required this.controller,
    required this.onTap,
    required this.onDelete,
  });

  final List<MaxContact> items;
  final ScrollController controller;
  final void Function(MaxContact) onTap;
  final void Function(MaxContact) onDelete;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scale = MediaQuery.textScalerOf(context);
    final headerExtent = 16 + scale.scale(16);
    final rowExtent = (30 + scale.scale(26) + scale.scale(20)).clamp(
      68.0,
      double.infinity,
    );
    final groups = <String, List<MaxContact>>{};
    final names = {for (final c in items) c.id: _sortName(c)};
    for (final c in items) {
      final name = names[c.id]!;
      final key =
          name.isNotEmpty && _alphabet.contains(name[0]) ? name[0] : '#';
      (groups[key] ??= []).add(c);
    }

    // The list stays lazy even when jumping to a letter far outside the viewport.
    final entries = <({String? letter, MaxContact? contact})>[];
    final offsets = <String, double>{};
    var offset = 0.0;
    for (final key in _alphabet.split('')) {
      final people = groups[key];
      if (people == null) continue;
      offsets[key] = offset;
      entries.add((letter: key, contact: null));
      offset += headerExtent;
      people.sort((a, b) => names[a.id]!.compareTo(names[b.id]!));
      for (final person in people) {
        entries.add((letter: null, contact: person));
        offset += rowExtent;
      }
    }
    final showIndex = items.length >= 16 && offsets.length > 1;
    return Row(
      children: [
        Expanded(
          child: ListView.builder(
            controller: controller,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: entries.length,
            itemExtentBuilder:
                (index, _) =>
                    index >= entries.length || entries[index].letter == null
                        ? rowExtent
                        : headerExtent,
            itemBuilder: (ctx, i) {
              final entry = entries[i];
              final c = entry.contact;
              if (c == null) {
                return Semantics(
                  header: true,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16, right: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        entry.letter!,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                );
              }
              final name = _nameOf(c);
              final phone = (c.phone ?? '').trim();
              return Dismissible(
                key: ValueKey('contact-${c.id}'),
                direction: DismissDirection.endToStart,
                background: Container(
                  color: colors.errorContainer,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Icon(
                    Icons.delete_outline,
                    color: colors.onErrorContainer,
                  ),
                ),
                confirmDismiss: (_) async {
                  onDelete(c);
                  return false;
                },
                child: InkWell(
                  onTap: () => onTap(c),
                  onLongPress: () => onDelete(c),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        MaxAvatar(name: name, url: c.avatarUrl, seed: c.id),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Container(
                            alignment: Alignment.centerLeft,
                            decoration:
                                i + 1 < entries.length &&
                                        entries[i + 1].contact != null
                                    ? BoxDecoration(
                                      border: Border(
                                        bottom: BorderSide(
                                          color: theme.dividerColor,
                                          width: .4,
                                        ),
                                      ),
                                    )
                                    : null,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    height: 1.25,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                                if (phone.isNotEmpty && phone != name) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    phone,
                                    style: TextStyle(
                                      fontSize: 14,
                                      height: 1.27,
                                      color: colors.onSurfaceVariant,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (showIndex)
          _AlphabetIndex(
            letters: offsets.keys.toList(),
            onSelect: (letter) {
              if (!controller.hasClients) return;
              final end = offset + 16 - controller.position.viewportDimension;
              if (end > 0) controller.jumpTo(offsets[letter]!.clamp(0.0, end));
            },
          ),
      ],
    );
  }
}

class _AlphabetIndex extends StatelessWidget {
  const _AlphabetIndex({required this.letters, required this.onSelect});

  final List<String> letters;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = (letters.length * 26.0).clamp(
          0.0,
          constraints.maxHeight,
        );
        if (height <= 0) return const SizedBox.shrink();
        void jump(double y) {
          final index = (y / height * letters.length).floor();
          onSelect(letters[index.clamp(0, letters.length - 1)]);
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapUp: (event) => jump(event.localPosition.dy),
          onVerticalDragStart: (event) => jump(event.localPosition.dy),
          onVerticalDragUpdate: (event) => jump(event.localPosition.dy),
          child: SizedBox(
            width: 36,
            height: height,
            child: Column(
              children: [
                for (final letter in letters)
                  Expanded(
                    child: Semantics(
                      container: true,
                      label: uiText("Перейти к {0}", [letter]),
                      button: true,
                      excludeSemantics: true,
                      onTap: () => onSelect(letter),
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            letter,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
