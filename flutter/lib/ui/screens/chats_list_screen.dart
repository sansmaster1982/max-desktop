import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/chat.dart';
import '../../data/max/models/contact.dart';
import '../../data/repositories/contacts_repository.dart' show isPeopleQuery;
import '../../data/repositories/messages_repository.dart';
import '../../state/chats_controller.dart';
import '../../state/connection_controller.dart';
import '../../state/contacts_controller.dart';
import '../../state/dark_chat.dart';
import '../../state/providers.dart';
import '../../state/chat_folders.dart';
import '../widgets/max_avatar.dart';
import '../widgets/connection_banner.dart';
import 'chat_screen.dart';
import 'contact_chat.dart';
import 'contacts_screen.dart';
import 'desktop_pane.dart';

final archivedChatsProvider = FutureProvider.autoDispose<List<MaxChat>>((
  ref,
) async {
  ref.watch(chatsListProvider);
  final db = await ref.watch(appDatabaseProvider.future);
  return db.archivedChats();
});

class ArchivedChatsScreen extends ConsumerWidget {
  const ArchivedChatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final archived = ref.watch(archivedChatsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(uiText("Архив"))),
      body: archived.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (_, __) => Center(
              child: TextButton(
                onPressed: () => ref.invalidate(archivedChatsProvider),
                child: Text(uiText("Загрузить архив ещё раз")),
              ),
            ),
        data:
            (items) =>
                items.isEmpty
                    ? Center(child: Text(uiText("Архив пуст")))
                    : ListView.separated(
                      itemCount: items.length,
                      itemBuilder: (_, i) => _ChatTile(chat: items[i]),
                      separatorBuilder:
                          (_, __) => const Divider(height: 1, indent: 76),
                    ),
      ),
    );
  }
}

class ChatsListScreen extends ConsumerStatefulWidget {
  const ChatsListScreen({super.key});

  @override
  ConsumerState<ChatsListScreen> createState() => _ChatsListScreenState();
}

class _ChatsListScreenState extends ConsumerState<ChatsListScreen> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  String _query = '';
  bool _searching = false;
  String _filter = 'all';
  final _selectedTab = GlobalKey();
  double _swipe = 0;
  int _lastSearchRequest = 0;
  Object? _loadingPage;
  Object? _failedPage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final desktop = DesktopPane.maybeOf(context);
    if (desktop == null || desktop.searchRequest == _lastSearchRequest) return;
    _lastSearchRequest = desktop.searchRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _select(String value) {
    if (value == _filter) return;
    final pane = DesktopPane.maybeOf(context);
    if (pane != null) {
      pane.selectFilter(value);
      return;
    }
    setState(() => _filter = value);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tab = _selectedTab.currentContext;
      if (tab == null || !mounted) return;
      Scrollable.ensureVisible(
        tab,
        alignment: .5,
        duration:
            MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  static String _fold(String s) => s.trim().toLowerCase().replaceAll('ё', 'е');
  @override
  void dispose() {
    _searchFocus.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _endSearch() {
    _searchFocus.unfocus();
    setState(() {
      _query = '';
      _searchCtrl.clear();
      _searching = false;
    });
  }

  Future<void> _searchContacts({bool searchOnOpen = false}) async {
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) return;
    _searchFocus.unfocus();
    final screen = ContactsScreen(
      initialQuery: query,
      searchOnOpen: searchOnOpen,
    );
    final pane = DesktopPane.maybeOf(context);
    if (pane == null) {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => screen));
      return;
    }

    // A dialog is on a separate route. Route the selected person back to
    // the existing right pane instead of opening a full-screen chat.
    final result = await showDialog<(int, String?)>(
      context: context,
      builder:
          (dialog) => Dialog(
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 520,
              height: 640,
              child: DesktopPane(
                selectedChat: pane.selectedChat,
                filter: pane.filter,
                searchRequest: pane.searchRequest,
                selectFilter: pane.selectFilter,
                newChat: pane.newChat,
                selectChat: (id, title) => Navigator.pop(dialog, (id, title)),
                child: screen,
              ),
            ),
          ),
    );
    if (!mounted ||
        result == null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    DesktopPane.maybeOf(context)?.selectChat(result.$1, result.$2);
  }

  Future<void> _refresh() async {
    final ok = await ref.read(chatsListProvider.notifier).refreshFromServer();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uiText("Не удалось обновить чаты. Показываем сохранённый список."),
          ),
        ),
      );
    }
  }

  Future<void> _moreChats(MessagesRepository repo) async {
    if (!repo.canLoadMoreChats || !ref.read(canRefreshChatsProvider)) return;
    final session = repo.client.callSession;
    if (session == null || identical(session, _loadingPage)) return;
    setState(() {
      _loadingPage = session;
      _failedPage = null;
    });
    try {
      // The first page can exactly repeat LOGIN. In that case advance once
      // so the first tap (or reaching the end) reveals older conversations.
      final before = ref.read(chatsListProvider).valueOrNull?.length;
      final more = await repo.loadMoreChats();
      if (mounted && more && identical(session, repo.client.callSession)) {
        await ref.read(chatsListProvider.notifier).refresh();
        if (mounted &&
            identical(session, repo.client.callSession) &&
            ref.read(canRefreshChatsProvider) &&
            ref.read(chatsListProvider).valueOrNull?.length == before) {
          await repo.loadMoreChats();
        }
      }
    } catch (_) {
      if (mounted && identical(session, _loadingPage)) _failedPage = session;
    } finally {
      if (mounted && identical(session, _loadingPage)) {
        setState(() => _loadingPage = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final list = ref.watch(chatsListProvider);
    final canRefresh = ref.watch(canRefreshChatsProvider);
    final chats = list.valueOrNull ?? const <MaxChat>[];
    final desktop = DesktopPane.maybeOf(context);
    if (desktop != null) _filter = desktop.filter;
    final folders = ref.watch(chatFoldersProvider);
    final active =
        folders.where((f) => 'folder/${f.id}' == _filter).firstOrNull;
    final selected =
        _filter.startsWith('folder/') && active == null ? 'all' : _filter;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final normal = colors.onSurfaceVariant;
    final all = chats.where((c) => !c.isHidden && !c.isArchived).toList();
    final pins = all.where((c) => c.isPinned).toList();
    final unread = all.where((c) => c.unreadCount > 0).toList();
    final countChannels = unread.where((c) => c.isChannel).length;
    final tabs = <(String, String, int, String)>[
      ('all', uiText("Все"), 0, uiText("Все чаты")),
      (
        'unread',
        uiText("Новые"),
        unread.length,
        uiText("Только непрочитанные"),
      ),
      ('channels', uiText("Каналы"), countChannels, uiText("Каналы")),
      for (final f in folders)
        ('folder/${f.id}', f.name, unread.where(f.contains).length, f.name),
      ('archive', uiText("Архив"), 0, uiText("Архив")),
    ];
    final matchesTitle = contactNameMatcher(_query);
    final contacts =
        _query.isEmpty
            ? const <MaxContact>[]
            : filterContacts(
              ref.watch(contactsListProvider).valueOrNull ?? const [],
              _query,
            );
    final matchingPeople = {
      for (final person in contacts)
        if (person.id > 0) person.id: person,
    };
    final visible =
        all.where((c) {
          if (selected == 'all' &&
              !_searching &&
              _query.isEmpty &&
              c.isEmptyDialog) {
            return false;
          }
          if (selected == 'unread' && c.unreadCount == 0) return false;
          if (selected == 'channels' && !c.isChannel) return false;
          if (active != null && !active.contains(c)) return false;
          if (_query.isEmpty) return true;
          if (!c.isGroup &&
              !c.isChannel &&
              !c.isSaved &&
              matchingPeople.containsKey(c.peerUserId)) {
            return true;
          }
          return matchesTitle(c.isSaved ? uiText("Избранное") : c.title) ||
              _fold(
                darkMessagePreview(c.lastMessagePreview ?? ''),
              ).contains(_query);
        }).toList();

    active?.orderFavorites(visible);

    // Deduplicate by peer ID, never by the numeric chat ID or group name.
    if (selected == 'all' && matchingPeople.isNotEmpty) {
      for (final chat in chats) {
        if (!chat.isGroup && !chat.isChannel) {
          matchingPeople.remove(chat.peerUserId);
        }
      }
    }
    final newPeople =
        selected == 'all'
            ? matchingPeople.values.toList()
            : const <MaxContact>[];

    Widget filter((String, String, int, String) item) {
      final (key, label, count, hint) = item;
      final current = key == selected;
      return Tooltip(
        message: hint,
        child: Semantics(
          selected: current,
          button: true,
          child: InkWell(
            onTap: () {
              if (key == 'archive') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ArchivedChatsScreen(),
                  ),
                );
                return;
              }
              _select(key);
            },
            child: Container(
              key: current ? _selectedTab : null,
              constraints: BoxConstraints(minWidth: key == 'archive' ? 48 : 74),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              child:
                  key == 'archive'
                      ? Icon(
                        Icons.archive_outlined,
                        size: 21,
                        color: normal,
                        semanticLabel: hint,
                      )
                      : Stack(
                        alignment: Alignment.center,
                        children: [
                          if (current)
                            Positioned(
                              bottom: 0,
                              left: 0,
                              right: 0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(3),
                                  ),
                                ),
                                child: const SizedBox(height: 3),
                              ),
                            ),
                          SizedBox(
                            height: double.infinity,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 164,
                                  ),
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: current ? colors.primary : normal,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (count > 0) ...[
                                  const SizedBox(width: 4),
                                  Container(
                                    key: ValueKey('unread-$key'),
                                    constraints: const BoxConstraints(
                                      minWidth: 20,
                                      minHeight: 20,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          current
                                              ? colors.primary
                                              : dark
                                              ? const Color(0xff58585a)
                                              : const Color(0xffe7e9ee),
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Center(
                                      heightFactor: 1,
                                      child: Text(
                                        count > 99 ? '99+' : '$count',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color:
                                              current
                                                  ? Colors.white
                                                  : dark
                                                  ? const Color(0xffdddddf)
                                                  : normal,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
            ),
          ),
        ),
      );
    }

    if (desktop != null && selected == 'archive') {
      return const ArchivedChatsScreen();
    }
    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _searching) _endSearch();
      },
      child: Scaffold(
        appBar:
            desktop != null
                ? AppBar(
                  automaticallyImplyLeading: false,
                  titleSpacing: 15,
                  title: Text(
                    tabs.firstWhere((tab) => tab.$1 == selected).$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 20,
                    ),
                  ),
                  actions: [
                    if (canRefresh)
                      IconButton(
                        icon: const Icon(Icons.refresh_rounded),
                        tooltip: uiText('Обновить'),
                        onPressed: _refresh,
                      ),
                    MaxAction(
                      icon: Icons.add_rounded,
                      tooltip: uiText('Новый чат'),
                      primary: true,
                      onPressed: desktop.newChat,
                    ),
                    const SizedBox(width: 8),
                  ],
                )
                : AppBar(
                  titleSpacing: 16,
                  automaticallyImplyLeading: false,
                  title:
                      _searching
                          ? TextField(
                            controller: _searchCtrl,
                            focusNode: _searchFocus,
                            autofocus: true,
                            onChanged: (s) => setState(() => _query = _fold(s)),
                            decoration: InputDecoration(
                              hintText: uiText("Поиск"),
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon:
                                  _searchCtrl.text.isEmpty
                                      ? null
                                      : IconButton(
                                        tooltip: uiText("Очистить поиск"),
                                        icon: const Icon(
                                          Icons.cancel_rounded,
                                          size: 19,
                                        ),
                                        onPressed:
                                            () => setState(() {
                                              _searchCtrl.clear();
                                              _query = '';
                                            }),
                                      ),
                            ),
                          )
                          : Row(
                            children: [
                              Flexible(
                                child: Text(
                                  uiText("Чаты"),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (pins.isNotEmpty &&
                                  MediaQuery.sizeOf(context).width >= 350 &&
                                  MediaQuery.textScalerOf(context).scale(20) <
                                      25)
                                _PinnedChats(chats: pins),
                            ],
                          ),
                  actions:
                      _searching
                          ? [
                            TextButton(
                              onPressed: _endSearch,
                              child: Text(uiText("Отмена")),
                            ),
                          ]
                          : [
                            MaxAction(
                              icon: Icons.search_rounded,
                              tooltip: uiText("Поиск"),
                              onPressed:
                                  () => setState(() => _searching = true),
                            ),
                            MaxAction(
                              icon: Icons.add_rounded,
                              tooltip: uiText("Новый чат"),
                              primary: true,
                              onPressed:
                                  () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => const ContactsScreen(),
                                    ),
                                  ),
                            ),
                            const SizedBox(width: 4),
                          ],
                ),
        body: Column(
          children: [
            const ConnectionBanner(),
            if (desktop != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 3, 12, 10),
                child: TextField(
                  key: const ValueKey('desktopSearch'),
                  controller: _searchCtrl,
                  focusNode: _searchFocus,
                  onChanged: (s) => setState(() => _query = _fold(s)),
                  decoration: InputDecoration(
                    hintText: uiText('Поиск чатов и людей'),
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon:
                        _query.isEmpty
                            ? null
                            : IconButton(
                              onPressed: _endSearch,
                              icon: const Icon(Icons.close, size: 18),
                            ),
                  ),
                ),
              )
            else
              SizedBox(
                height:
                    MediaQuery.textScalerOf(context).scale(16).clamp(16, 32) +
                    24,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Row(children: [for (final tab in tabs) filter(tab)]),
                  ),
                ),
              ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) => _swipe = 0,
                onHorizontalDragUpdate: (drag) => _swipe += drag.delta.dx,
                onHorizontalDragEnd: (drag) {
                  if (desktop != null) return;
                  final velocity = drag.primaryVelocity ?? 0;
                  if (_swipe.abs() < 56 && velocity.abs() < 450) return;
                  final left = (velocity.abs() < 450 ? _swipe : velocity) < 0;
                  final next =
                      tabs.indexWhere((tab) => tab.$1 == selected) +
                      (left ? 1 : -1);
                  // The archive is a separate screen. Only open it on tap.
                  if (next >= 0 && next < tabs.length - 1) {
                    _select(tabs[next].$1);
                  }
                },
                child: list.when(
                  loading:
                      () => const Center(child: CircularProgressIndicator()),
                  error:
                      (_, __) => Center(
                        child: TextButton(
                          onPressed: () => ref.invalidate(chatsListProvider),
                          child: Text(uiText("Загрузить чаты ещё раз")),
                        ),
                      ),
                  data:
                      (_) => RefreshIndicator(
                        notificationPredicate:
                            (notification) =>
                                canRefresh &&
                                defaultScrollNotificationPredicate(
                                  notification,
                                ),
                        onRefresh: _refresh,
                        child: _results(selected, visible, newPeople),
                      ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _results(
    String selected,
    List<MaxChat> visible,
    List<MaxContact> people,
  ) {
    final pixel = 1 / MediaQuery.devicePixelRatioOf(context);
    final query = _searchCtrl.text.trim();
    final canSearchMax = isPeopleQuery(query) || contactPhone(query) != null;
    Widget divider(BuildContext _, int __) =>
        Divider(height: pixel * 2, thickness: pixel, indent: 80);
    Widget heading(String text) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.labelLarge),
      ),
    );

    final repo =
        selected == 'all' &&
                _query.isEmpty &&
                !_searching &&
                ref.read(canRefreshChatsProvider) &&
                ref.exists(messagesRepositoryProvider)
            ? ref.read(messagesRepositoryProvider).valueOrNull
            : null;
    final page = repo != null && repo.canLoadMoreChats ? repo : null;
    final loading =
        page != null && identical(page.client.callSession, _loadingPage);
    final failed =
        page != null && identical(page.client.callSession, _failedPage);
    final results = CustomScrollView(
      key:
          _query.isEmpty
              ? PageStorageKey((selected, true))
              : ValueKey((selected, _query)),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (canSearchMax)
          SliverToBoxAdapter(
            child: TextButton.icon(
              onPressed: () => _searchContacts(searchOnOpen: true),
              icon: const Icon(Icons.person_search_outlined),
              label: Text(uiText('Найти человека в MAX')),
            ),
          )
        else if (_query.isNotEmpty && (people.isNotEmpty || visible.isNotEmpty))
          SliverToBoxAdapter(
            child: TextButton.icon(
              onPressed: _searchContacts,
              icon: const Icon(Icons.contacts_outlined),
              label: Text(uiText('Искать в контактах')),
            ),
          ),
        if (people.isNotEmpty) ...[
          heading(uiText('Контакты')),
          SliverList.separated(
            itemCount: people.length,
            separatorBuilder: divider,
            itemBuilder: (_, i) {
              final person = people[i];
              final phone = person.phone?.trim() ?? '';
              final name = person.name?.trim() ?? '';
              final title =
                  name.isNotEmpty
                      ? name
                      : phone.isNotEmpty
                      ? phone
                      : uiText('Контакт {0}', [person.id]);
              return ListTile(
                key: ValueKey('chatSearchPerson-${person.id}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                leading: MaxAvatar(
                  name: title,
                  seed: person.id,
                  url: person.avatarUrl,
                ),
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle:
                    phone.isNotEmpty && phone != title
                        ? Text(
                          phone,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                        : null,
                onTap: () => openContactChat(context, ref, person),
              );
            },
          ),
          if (visible.isNotEmpty) heading(uiText('Чаты')),
        ],
        if (visible.isNotEmpty)
          SliverList.separated(
            itemCount: visible.length,
            separatorBuilder: divider,
            itemBuilder: (_, i) => _ChatTile(chat: visible[i]),
          )
        else if (people.isEmpty && page == null)
          SliverFillRemaining(
            hasScrollBody: false,
            child:
                _query.isEmpty && selected != 'all'
                    ? Center(
                      child: TextButton.icon(
                        onPressed: () => _select('all'),
                        icon: const Icon(Icons.forum_outlined),
                        label: Text(switch (selected) {
                          'unread' => uiText(
                            'Всё прочитано. Показать все чаты',
                          ),
                          'channels' => uiText(
                            'Каналов пока нет. Показать все чаты',
                          ),
                          _ => uiText('Папка пуста. Показать все чаты'),
                        }),
                      ),
                    )
                    : _EmptyState(
                      onSearchContacts: _query.isEmpty ? null : _searchContacts,
                    ),
          ),
        if (page != null)
          SliverToBoxAdapter(
            child: Center(
              child:
                  loading
                      ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator(),
                      )
                      : TextButton.icon(
                        onPressed: () => _moreChats(page),
                        icon: Icon(failed ? Icons.refresh : Icons.expand_more),
                        label: Text(
                          failed
                              ? uiText('Загрузить чаты ещё раз')
                              : uiText('Загрузить ещё чаты'),
                        ),
                      ),
            ),
          ),
      ],
    );
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (event) {
        if (page != null &&
            !loading &&
            !failed &&
            event.depth == 0 &&
            (event.scrollDelta ?? 0) > 0 &&
            event.metrics.extentAfter < 160) {
          _moreChats(page);
        }
        return false;
      },
      child: results,
    );
  }
}

class _PinnedChats extends StatelessWidget {
  const _PinnedChats({required this.chats});
  final List<MaxChat> chats;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final scheme = Theme.of(context).colorScheme;
    final shown = chats.take(3).toList();
    final spacing =
        shown.any((c) => c.avatarUrl?.isNotEmpty != true) ? 20.0 : 15.0;
    return Tooltip(
      message: uiText("Закреплённые чаты"),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap:
            () => showModalBottomSheet<void>(
              context: context,
              showDragHandle: true,
              backgroundColor: scheme.surface,
              builder:
                  (sheet) => SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          uiText("Закреплённые чаты"),
                          style: Theme.of(sheet).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Flexible(
                          child: Consumer(
                            builder: (_, ref, __) {
                              final pinned =
                                  ref
                                      .watch(chatsListProvider)
                                      .valueOrNull
                                      ?.where(
                                        (c) =>
                                            c.isPinned &&
                                            !c.isArchived &&
                                            !c.isHidden,
                                      )
                                      .toList() ??
                                  const <MaxChat>[];
                              if (pinned.isEmpty) {
                                return Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Text(uiText("Нет закреплённых чатов")),
                                );
                              }
                              return ListView.builder(
                                shrinkWrap: true,
                                itemCount: pinned.length,
                                itemBuilder:
                                    (_, i) => _ChatTile(
                                      chat: pinned[i],
                                      inSheet: true,
                                    ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
            ),
        child: ExcludeSemantics(
          child: SizedBox(
            width: 48 + (shown.length - 1) * spacing,
            height: 48,
            child: Stack(
              children: [
                for (final (i, chat) in shown.indexed.toList().reversed)
                  Positioned(
                    top: 10,
                    left: 7 + spacing * i,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [scheme.primary, const Color(0xff8c53ed)],
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: CircleAvatar(
                          radius: 14,
                          backgroundColor: scheme.surface,
                          child: MaxAvatar(
                            name:
                                chat.isSaved
                                    ? uiText("Избранное")
                                    : chat.title ?? uiText("Чат"),
                            saved: chat.isSaved,
                            radius: 12,
                            url: chat.avatarUrl,
                            seed: chat.peerUserId ?? chat.id,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({this.onSearchContacts});
  final VoidCallback? onSearchContacts;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              onSearchContacts == null
                  ? Icons.forum_outlined
                  : Icons.search_off,
              size: 56,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            const SizedBox(height: 16),
            Text(
              onSearchContacts == null
                  ? uiText("Чатов пока нет")
                  : uiText("Ничего не найдено"),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              onSearchContacts == null
                  ? uiText("Нажмите «+» вверху, чтобы начать новый чат.")
                  : uiText("В списке чатов нет совпадений."),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (onSearchContacts != null)
              TextButton.icon(
                icon: const Icon(Icons.contacts_outlined),
                label: Text(uiText("Искать в контактах")),
                onPressed: onSearchContacts,
              ),
          ],
        ),
      ),
    );
  }
}

class _ChatTile extends ConsumerWidget {
  const _ChatTile({required this.chat, this.inSheet = false});
  final MaxChat chat;
  final bool inSheet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final scheme = Theme.of(context).colorScheme;
    final time =
        chat.lastMessageTimeMs == null
            ? ''
            : _formatTime(
              DateTime.fromMillisecondsSinceEpoch(chat.lastMessageTimeMs!),
            );
    final name =
        chat.isSaved
            ? uiText("Избранное")
            : chat.title?.trim().isNotEmpty == true
            ? chat.title!.trim()
            : chat.isChannel
            ? uiText("Канал")
            : chat.isGroup
            ? uiText("Группа")
            : uiText("Диалог");
    final muted = chat.isMuted;
    final gray = scheme.onSurfaceVariant;
    final preview =
        darkMessagePreview(
          chat.lastMessagePreview ?? '',
        ).replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final hasBadge = chat.unreadCount > 0;
    final pane = DesktopPane.maybeOf(context);
    return InkWell(
      onLongPress: inSheet ? null : () => _showActions(context, ref, chat),
      onSecondaryTap:
          pane == null || inSheet
              ? null
              : () => _showActions(context, ref, chat),
      onTap: () async {
        if (pane != null && !inSheet) {
          pane.selectChat(chat.id, chat.title);
          await ref.read(chatsListProvider.notifier).markRead(chat.id);
          return;
        }
        await ref.read(chatsListProvider.notifier).markRead(chat.id);
        if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        final navigator = Navigator.of(context);
        if (inSheet) navigator.pop();
        navigator.push(
          MaterialPageRoute(
            builder: (_) => ChatScreen(chatId: chat.id, title: chat.title),
          ),
        );
      },
      child: Ink(
        color:
            pane?.selectedChat == chat.id
                ? scheme.primary.withValues(alpha: .12)
                : chat.isPinned && !inSheet
                ? (scheme.brightness == Brightness.dark
                    ? const Color(0xff25262d)
                    : const Color(0xfff3f5fa))
                : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            MaxAvatar(
              name: name,
              saved: chat.isSaved,
              seed: chat.peerUserId ?? chat.id,
              url: chat.avatarUrl,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 62),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment:
                      preview.isEmpty && !hasBadge
                          ? MainAxisAlignment.center
                          : MainAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (chat.isChannel || chat.isGroup) ...[
                          Icon(
                            chat.isChannel
                                ? Icons.campaign_rounded
                                : Icons.group_rounded,
                            color: scheme.onSurface,
                            size: 16,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    height: 1.25,
                                    fontWeight: FontWeight.w500,
                                    letterSpacing: 0,
                                  ),
                                ),
                              ),
                              if (muted)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    Icons.volume_off_rounded,
                                    color: gray,
                                    size: 15,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (time.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Text(
                            time,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: gray,
                            ),
                          ),
                        ],
                        if (chat.isPinned)
                          Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: Icon(
                              Icons.push_pin_rounded,
                              color: gray,
                              size: 16,
                            ),
                          ),
                      ],
                    ),
                    if (preview.isNotEmpty || hasBadge) ...[
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              preview,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 20 / 15,
                                color: gray,
                                letterSpacing: 0,
                              ),
                            ),
                          ),
                          if (hasBadge) const SizedBox(width: 8),
                          if (hasBadge)
                            Container(
                              constraints: const BoxConstraints(
                                minWidth: 20,
                                minHeight: 20,
                              ),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                color:
                                    muted
                                        ? const Color(0xff70737c)
                                        : scheme.primary,
                              ),
                              child: Text(
                                chat.unreadCount > 999
                                    ? '999+'
                                    : '${chat.unreadCount}',
                                style: const TextStyle(
                                  fontSize: 13,
                                  height: 1.24,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showActions(
    BuildContext context,
    WidgetRef ref,
    MaxChat c,
  ) async {
    final notifier = ref.read(chatsListProvider.notifier);
    await showModalBottomSheet<void>(
      context: context,
      builder:
          (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(
                    c.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                  ),
                  title: Text(
                    c.isPinned ? uiText("Открепить") : uiText("Закрепить"),
                  ),
                  onTap: () {
                    notifier.togglePin(c.id, !c.isPinned);
                    Navigator.of(ctx).pop();
                  },
                ),
                ListTile(
                  leading: Icon(
                    c.isMuted
                        ? Icons.notifications_off
                        : Icons.notifications_off_outlined,
                  ),
                  title: Text(
                    c.isMuted
                        ? uiText("Включить уведомления")
                        : uiText("Отключить уведомления"),
                  ),
                  onTap: () {
                    notifier.toggleMute(c.id, !c.isMuted);
                    Navigator.of(ctx).pop();
                  },
                ),
                ListTile(
                  leading: Icon(
                    c.isArchived
                        ? Icons.unarchive_outlined
                        : Icons.archive_outlined,
                  ),
                  title: Text(
                    c.isArchived
                        ? uiText("Вернуть из архива")
                        : uiText("Архивировать"),
                  ),
                  onTap: () {
                    notifier.toggleArchive(c.id, !c.isArchived);
                    Navigator.of(ctx).pop();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.mark_chat_read_outlined),
                  title: Text(uiText("Прочитано")),
                  onTap: () {
                    notifier.markRead(c.id);
                    Navigator.of(ctx).pop();
                  },
                ),
              ],
            ),
          ),
    );
  }

  static String _formatTime(DateTime dt) {
    final now = DateTime.now();
    final same =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    if (same) return DateFormat.Hm().format(dt);
    final yest = now.subtract(const Duration(days: 1));
    if (dt.year == yest.year && dt.month == yest.month && dt.day == yest.day) {
      return uiText("Вчера");
    }
    if (now.difference(dt).inDays < 7) return DateFormat.E().format(dt);
    return DateFormat.MMMd().format(dt);
  }
}
