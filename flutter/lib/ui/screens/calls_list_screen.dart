import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/chat.dart';
import '../../state/call_history.dart';
import '../../state/chats_controller.dart';
import '../../state/ordinary_call.dart';
import '../../state/providers.dart';
import '../widgets/max_avatar.dart';
import 'contacts_screen.dart';

bool get supportsOrdinaryCalls =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.iOS);

String get _unsupportedPlatform =>
    uiText("Звонки доступны на Windows, Android и iOS 15 или новее.");

bool canCallChat(MaxChat? chat) =>
    chat != null &&
    !chat.isSaved &&
    !chat.isGroup &&
    !chat.isChannel &&
    !chat.isHidden &&
    (chat.peerUserId ?? 0) > 0;
String _name(MaxChat chat) =>
    (chat.title ?? '').trim().isEmpty
        ? uiText("Контакт {0}", [chat.peerUserId])
        : chat.title!.trim();

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<void> showMaxCall(
  BuildContext context, {
  required MaxChat? chat,
  required bool video,
  @visibleForTesting Future<String> Function()? launcher,
}) async {
  if (!supportsOrdinaryCalls) {
    _notice(context, _unsupportedPlatform);
    return;
  }
  if (chat == null || !canCallChat(chat)) {
    _notice(context, uiText("Выберите личный чат с известным собеседником."));
    return;
  }
  final scope = ProviderScope.containerOf(context, listen: false);
  final client = scope.read(maxClientProvider);
  final owner = client.myProfileId;
  final session = client.callSession;
  FocusScope.of(context).unfocus();
  if (launcher == null && session == null) {
    _notice(context, callReadiness(client));
    return;
  }
  final title = _name(chat);
  final windows = defaultTargetPlatform == TargetPlatform.windows;
  final permission =
      windows
          ? video
              ? uiText(
                "Разрешить MAXIM использовать микрофон и камеру на время этого звонка?",
              )
              : uiText(
                "Разрешить MAXIM использовать микрофон на время этого звонка?",
              )
          : '';
  final proceed = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            video
                ? uiText("Видеозвонок в MAXIM")
                : uiText("Аудиозвонок в MAXIM"),
          ),
          content: Text(
            uiText(
                  "Позвонить «{0}»?\n\nОбычный звонок без защиты Dark Message.",
                  [title],
                ) +
                (windows ? '\n\n$permission' : ''),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(uiText("Отмена")),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                windows ? uiText("Разрешить и позвонить") : uiText("Позвонить"),
              ),
            ),
          ],
        ),
  );
  if (proceed != true || !context.mounted) return;
  try {
    if (launcher != null) {
      final outcome = await launcher();
      if (context.mounted) _notice(context, outcome);
      return;
    }
    final repo = await scope.read(chatsRepositoryProvider.future);
    final row = await repo.get(chat.id);
    if (!context.mounted) return;
    if (!identical(client, scope.read(maxClientProvider)) ||
        !identical(session, client.callSession)) {
      _notice(
        context,
        uiText("Соединение с MAX изменилось. Повторите звонок."),
      );
      return;
    }
    if (owner == null ||
        client.myProfileId != owner ||
        !canCallChat(row) ||
        row!.peerUserId != chat.peerUserId ||
        row.peerUserId == client.myProfileId) {
      _notice(
        context,
        uiText("Не удалось подтвердить собеседника. Откройте чат заново."),
      );
      return;
    }
    Future<void> recordCall() async {
      if (!identical(session, client.callSession) ||
          owner != client.myProfileId) {
        return;
      }
      try {
        await scope
            .read(callHistoryProvider.notifier)
            .record(peerId: row.peerUserId!, video: video);
      } catch (_) {
        if (context.mounted) {
          _notice(context, uiText("Не удалось сохранить запись о звонке."));
        }
      }
    }

    final outcome = await runOrdinaryCall(
      client: client,
      check: false,
      video: video,
      title: title,
      peerUserId: row.peerUserId,
      onStarted: () => unawaited(recordCall()),
    );
    if (context.mounted) _notice(context, outcome);
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        uiText("Не удалось начать звонок. Проверьте соединение."),
      );
    }
  }
}

class CallsListScreen extends ConsumerStatefulWidget {
  const CallsListScreen({super.key, this.picking = false});

  final bool picking;

  @override
  ConsumerState<CallsListScreen> createState() => _CallsState();
}

enum _CallKind { all, audio, video }

enum _CallMenu { search, diagnostics, clear }

class _CallsState extends ConsumerState<CallsListScreen> {
  final _search = TextEditingController();
  bool _searching = false;
  _CallKind _kind = _CallKind.all;
  String get _query => _fold(_search.text);
  static String _fold(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'\s+'), ' ');

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _diagnostics() => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder:
        (context) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  uiText("Диагностика звонков"),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                Text(
                  uiText(
                    "«Проверить доступ» проверяет вход в сервис звонков MAX.",
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  uiText(
                    "«Проверить модуль» проверяет, загружается ли компонент звонков и получены ли его настройки.",
                  ),
                ),
                const SizedBox(height: 16),
                const ModuleCheck(signedIn: true),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(uiText("Закрыть")),
                  ),
                ),
              ],
            ),
          ),
        ),
  );

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Очистить историю звонков?")),
            content: Text(
              uiText("Все записи этого аккаунта удалятся с устройства."),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(uiText("Очистить")),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(callHistoryProvider.notifier).clear();
      if (mounted) setState(() => _kind = _CallKind.all);
    } catch (_) {
      if (mounted) {
        _notice(context, uiText("Не удалось очистить историю звонков."));
      }
    }
  }

  Widget _searchField() => TextField(
    controller: _search,
    autofocus: !widget.picking,
    textInputAction: TextInputAction.search,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      hintText: uiText("Поиск по имени"),
      prefixIcon: const Icon(Icons.search),
      suffixIcon:
          _search.text.isEmpty
              ? null
              : IconButton(
                tooltip: uiText("Очистить поиск"),
                icon: const Icon(Icons.cancel_rounded, size: 19),
                onPressed: () => setState(_search.clear),
              ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    if (!supportsOrdinaryCalls) {
      return Scaffold(
        appBar: AppBar(title: Text(uiText("Звонки"))),
        body: Center(child: Text(_unsupportedPlatform)),
      );
    }
    final theme = Theme.of(context);
    final rows = ref.watch(chatsListProvider);
    final owner = ref.watch(maxClientProvider).myProfileId;
    final history =
        widget.picking || owner == null ? null : ref.watch(callHistoryProvider);
    final query = _query;
    final byPeer = <int, MaxChat>{};
    for (final chat in rows.valueOrNull ?? const <MaxChat>[]) {
      if (!canCallChat(chat) || chat.peerUserId == owner || chat.isArchived) {
        continue;
      }
      if (query.isNotEmpty && !_fold(_name(chat)).contains(query)) continue;
      byPeer.putIfAbsent(chat.peerUserId!, () => chat);
    }
    final people = byPeer.values.toList();
    final allCalls = history?.valueOrNull ?? const <OutgoingCall>[];
    // Never surface an archived, hidden or deleted conversation through history.
    final visible =
        allCalls.where((c) => byPeer.containsKey(c.peerId)).toList();
    // History only records outgoing calls. Never infer a missed call from a
    // missing duration or reveal a hidden conversation through a filter.
    final showFilters =
        !_searching &&
        visible.any((call) => call.video) &&
        visible.any((call) => !call.video);
    final recent =
        !showFilters || _kind == _CallKind.all
            ? visible
            : visible
                .where((call) => call.video == (_kind == _CallKind.video))
                .toList();
    final showRecent =
        recent.isNotEmpty || (allCalls.isNotEmpty && !_searching);
    final showPeople = widget.picking || _searching || recent.isEmpty;
    final label = theme.textTheme.titleSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title:
            _searching
                ? _searchField()
                : Text(
                  widget.picking ? uiText("Новый звонок") : uiText("Звонки"),
                ),
        actions: [
          if (_searching)
            TextButton(
              onPressed:
                  () => setState(() {
                    _searching = false;
                    _search.clear();
                  }),
              child: Text(uiText("Отмена")),
            )
          else if (!widget.picking) ...[
            PopupMenuButton<_CallMenu>(
              tooltip: uiText("Меню звонков"),
              icon: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const SizedBox.square(
                  dimension: 32,
                  child: Icon(Icons.more_vert_rounded, size: 22),
                ),
              ),
              onSelected: (action) {
                if (!mounted) return;
                switch (action) {
                  case _CallMenu.search:
                    setState(() => _searching = true);
                  case _CallMenu.diagnostics:
                    unawaited(_diagnostics());
                  case _CallMenu.clear:
                    unawaited(_confirmClear());
                }
              },
              itemBuilder:
                  (_) => [
                    PopupMenuItem(
                      value: _CallMenu.search,
                      child: Text(uiText("Поиск")),
                    ),
                    PopupMenuItem(
                      value: _CallMenu.diagnostics,
                      child: Text(uiText("Диагностика звонков")),
                    ),
                    if (allCalls.isNotEmpty)
                      PopupMenuItem(
                        value: _CallMenu.clear,
                        child: Text(uiText("Очистить историю")),
                      ),
                  ],
            ),
            const SizedBox(width: 4),
          ],
        ],
      ),
      body: Column(
        children: [
          if (!widget.picking && !_searching)
            ListTile(
              minLeadingWidth: 24,
              leading: Icon(
                Icons.phone_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(
                uiText("Позвонить контакту"),
                style: TextStyle(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onTap:
                  () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const CallsListScreen(picking: true),
                    ),
                  ),
            ),
          if (showFilters)
            DefaultTabController(
              length: _CallKind.values.length,
              initialIndex: _kind.index,
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelStyle: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
                labelColor: theme.colorScheme.primary,
                unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                indicatorSize: TabBarIndicatorSize.label,
                indicatorWeight: 3,
                dividerHeight: 0,
                onTap:
                    (index) => setState(() {
                      _kind = _CallKind.values[index];
                    }),
                tabs: [
                  Tab(text: uiText("Все")),
                  Tab(text: uiText("Аудио")),
                  Tab(text: uiText("Видео")),
                ],
              ),
            ),
          if (widget.picking)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: _searchField(),
            ),
          Expanded(
            child: CustomScrollView(
              key: ValueKey((
                _searching,
                showFilters ? _kind : _CallKind.all,
                query,
              )),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (history?.hasError == true)
                  SliverToBoxAdapter(
                    child: TextButton(
                      onPressed: () => ref.invalidate(callHistoryProvider),
                      child: Text(uiText("Загрузить историю ещё раз")),
                    ),
                  ),
                if (showRecent) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Text(uiText("Исходящие"), style: label),
                    ),
                  ),
                  SliverList.separated(
                    separatorBuilder:
                        (_, __) =>
                            const Divider(height: 1, thickness: .4, indent: 84),
                    itemCount: recent.length,
                    itemBuilder:
                        (_, i) => _CallRow(
                          chat: byPeer[recent[i].peerId]!,
                          recent: recent[i],
                        ),
                  ),
                ],
                if (showPeople && people.isNotEmpty) ...[
                  if (!widget.picking)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Text(uiText("Кому позвонить"), style: label),
                      ),
                    ),
                  SliverList.separated(
                    separatorBuilder:
                        (_, __) =>
                            const Divider(height: 1, thickness: .4, indent: 84),
                    itemCount: people.length,
                    itemBuilder: (_, i) => _CallRow(chat: people[i]),
                  ),
                ],
                if (people.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child:
                            rows.isLoading
                                ? const CircularProgressIndicator()
                                : rows.hasError
                                ? TextButton(
                                  onPressed:
                                      () => ref.invalidate(chatsListProvider),
                                  child: Text(uiText("Загрузить чаты ещё раз")),
                                )
                                : query.isNotEmpty
                                ? Text(uiText("Ничего не найдено"))
                                : Column(
                                  children: [
                                    Text(
                                      uiText("Для звонка начните личный чат."),
                                      textAlign: TextAlign.center,
                                    ),
                                    TextButton(
                                      onPressed:
                                          () => Navigator.of(
                                            context,
                                          ).push<void>(
                                            MaterialPageRoute(
                                              builder:
                                                  (_) => const ContactsScreen(),
                                            ),
                                          ),
                                      child: Text(uiText("Открыть контакты")),
                                    ),
                                  ],
                                ),
                      ),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CallRow extends StatelessWidget {
  const _CallRow({required this.chat, this.recent});

  final MaxChat chat;
  final OutgoingCall? recent;

  String _subtitle(OutgoingCall call) {
    final type = call.video ? uiText("Видео") : uiText("Аудио");
    final date = DateFormat(
      call.started.year == DateTime.now().year
          ? 'dd.MM, HH:mm'
          : 'dd.MM.yyyy, HH:mm',
    ).format(call.started);
    return '$type · $date';
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final name = _name(chat);
    final theme = Theme.of(context);
    final call = recent;
    void start(bool video) {
      FocusScope.of(context).unfocus();
      showMaxCall(context, chat: chat, video: video);
    }

    return InkWell(
      onTap: () => start(call?.video ?? false),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          children: [
            MaxAvatar(name: name, url: chat.avatarUrl, seed: chat.peerUserId),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (call != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      _subtitle(call),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.27,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (call == null || !call.video)
              IconButton(
                tooltip: uiText("Аудиозвонок"),
                color: theme.colorScheme.primary,
                onPressed: () => start(false),
                icon: Icon(
                  Icons.phone_outlined,
                  semanticLabel: uiText("Аудиозвонок"),
                ),
              ),
            if (call == null || call.video)
              IconButton(
                tooltip: uiText("Видеозвонок"),
                color: theme.colorScheme.primary,
                onPressed: () => start(true),
                icon: Icon(
                  Icons.videocam_outlined,
                  semanticLabel: uiText("Видеозвонок"),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The local module check and the opt-in online access check never dial.
class ModuleCheck extends ConsumerStatefulWidget {
  const ModuleCheck({super.key, required this.signedIn});
  final bool signedIn;
  @override
  ConsumerState<ModuleCheck> createState() => _ModuleCheckState();
}

class _ModuleCheckState extends ConsumerState<ModuleCheck> {
  bool _busy = false;
  String? _result;

  Future<void> _check({bool access = false}) async {
    if (_busy || (access && !widget.signedIn)) return;
    final client = ref.read(maxClientProvider);
    setState(() {
      _busy = true;
      _result = null;
    });
    final text =
        access
            ? await checkCallAccess(client)
            : await runOrdinaryCall(
              client: client,
              check: true,
              video: false,
              title: '',
            );
    if (mounted) {
      setState(() {
        _result =
            !identical(client, ref.read(maxClientProvider))
                ? null
                : widget.signedIn &&
                    !access &&
                    text == uiText("Модуль звонков готов.")
                ? '$text\n${callReadiness(client)}'
                : text;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment:
        widget.signedIn ? CrossAxisAlignment.start : CrossAxisAlignment.center,
    children: [
      Wrap(
        spacing: 8,
        children: [
          if (widget.signedIn)
            FilledButton.tonal(
              onPressed: _busy ? null : () => _check(access: true),
              child: Text(uiText("Проверить доступ")),
            ),
          if (widget.signedIn)
            TextButton(
              onPressed: _busy ? null : () => _check(),
              child: Text(uiText("Проверить модуль")),
            )
          else
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _check(),
              icon: const Icon(Icons.health_and_safety_outlined),
              label: Text(
                _busy
                    ? uiText("Проверяем…")
                    : uiText("Проверить модуль звонков"),
              ),
            ),
        ],
      ),
      Semantics(
        container: true,
        liveRegion: true,
        child: Text(
          _busy
              ? uiText("Проверяем…")
              : _result ??
                  (defaultTargetPlatform == TargetPlatform.iOS
                      ? uiText(
                        "Проверка без звонка, микрофона и камеры. Нужна iOS 15 или новее.",
                      )
                      : uiText("Проверка без звонка, микрофона и камеры.")),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ],
  );
}
