import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/chat.dart';
import '../../state/chat_folders.dart';
import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import '../widgets/max_avatar.dart';

class FoldersScreen extends ConsumerWidget {
  const FoldersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final card = dark ? colors.surfaceContainerHighest : Colors.white;
    final accent = dark ? const Color(0xff79b4ff) : colors.primary;
    final owner = ref.watch(maxClientProvider).myProfileId;
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    return Scaffold(
      backgroundColor: dark ? colors.surface : const Color(0xfff1f3f7),
      appBar: AppBar(title: Text(uiText("Папки чатов"))),
      body:
          owner == null || owner <= 0
              ? Center(
                child: Text(uiText("Войдите в аккаунт, чтобы создать папки.")),
              )
              : ref
                  .watch(folderStoreProvider)
                  .when(
                    loading:
                        () => const Center(child: CircularProgressIndicator()),
                    error:
                        (_, __) => Center(
                          child: TextButton(
                            onPressed:
                                () => ref.invalidate(folderStoreProvider),
                            child: Text(uiText("Загрузить папки ещё раз")),
                          ),
                        ),
                    data:
                        (folders) => SafeArea(
                          child: ListView(
                            padding: const EdgeInsets.all(14),
                            children: [
                              Material(
                                color: card,
                                borderRadius: BorderRadius.circular(18),
                                clipBehavior: Clip.antiAlias,
                                child: Column(
                                  children: [
                                    ListTile(
                                      leading: const Icon(
                                        Icons.create_new_folder_outlined,
                                      ),
                                      title: Text(uiText("Создать папку")),
                                      iconColor: accent,
                                      textColor: accent,
                                      onTap: () => _edit(context, owner),
                                    ),
                                    if (windows) _SyncFolders(owner: owner),
                                    for (final folder in folders) ...[
                                      const Divider(height: 1, indent: 56),
                                      ListTile(
                                        key: ValueKey(folder.id),
                                        leading: Icon(
                                          folder.fromMax
                                              ? Icons.cloud_outlined
                                              : Icons.folder_outlined,
                                          color: accent,
                                        ),
                                        title: Text(
                                          folder.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: _FolderCount(folder: folder),
                                        onTap:
                                            folder.fromMax
                                                ? null
                                                : () => _edit(
                                                  context,
                                                  owner,
                                                  folder,
                                                ),
                                        trailing:
                                            folder.fromMax
                                                ? const Text('MAX')
                                                : IconButton(
                                                  tooltip: uiText(
                                                    "Удалить папку",
                                                  ),
                                                  icon: const Icon(
                                                    Icons
                                                        .delete_outline_rounded,
                                                  ),
                                                  onPressed:
                                                      () => _delete(
                                                        context,
                                                        ref,
                                                        owner,
                                                        folder,
                                                      ),
                                                ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(14),
                                child: Text(
                                  windows
                                      ? uiText(
                                        "Папки из MAX доступны только для чтения. Ваши папки на этом устройстве сохраняются отдельно.",
                                      )
                                      : uiText(
                                        "Папки появятся над списком чатов. Они хранятся в этом MAXIM только на вашем устройстве, отдельно для каждого аккаунта.",
                                      ),
                                  style: Theme.of(
                                    context,
                                  ).textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                  ),
    );
  }

  void _edit(BuildContext context, int owner, [ChatFolder? folder]) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _FolderEditor(owner: owner, folder: folder),
      ),
    );
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    int owner,
    ChatFolder folder,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(uiText("Удалить папку «{0}»?", [folder.name])),
            content: Text(uiText("Все чаты останутся в общем списке.")),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(uiText("Отмена")),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(
                  uiText("Удалить"),
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ),
            ],
          ),
    );
    if (!context.mounted ||
        confirmed != true ||
        ref.read(maxClientProvider).myProfileId != owner) {
      return;
    }
    try {
      await ref.read(folderStoreProvider.notifier).remove(folder.id);
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uiText("Не удалось удалить папку. Попробуйте ещё раз."),
          ),
        ),
      );
    }
  }
}

class _FolderCount extends ConsumerWidget {
  const _FolderCount({required this.folder});
  final ChatFolder folder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count =
        folder.fromMax || folder.filters.isNotEmpty
            ? ref
                .watch(chatsListProvider)
                .valueOrNull
                ?.where(folder.contains)
                .length
            : folder.chatIds.length;
    return Text(uiText("Чатов в папке — {0}", [count ?? '…']));
  }
}

class _SyncFolders extends ConsumerStatefulWidget {
  const _SyncFolders({required this.owner});
  final int owner;

  @override
  ConsumerState<_SyncFolders> createState() => _SyncFoldersState();
}

class _SyncFoldersState extends ConsumerState<_SyncFolders> {
  bool _busy = false;

  Future<void> _refresh() async {
    final owner = widget.owner;
    if (_busy || ref.read(maxClientProvider).myProfileId != owner) return;
    setState(() => _busy = true);
    String status;
    try {
      final skipped =
          await ref.read(folderStoreProvider.notifier).refreshFromMax();
      status =
          skipped == 0
              ? uiText('Папки обновлены')
              : uiText('Некоторые папки используют неподдерживаемые фильтры.');
    } catch (_) {
      status = uiText('Не удалось обновить папки. Попробуйте позже.');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (ref.read(maxClientProvider).myProfileId == owner) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(status)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading:
          _busy
              ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : const Icon(Icons.cloud_download_outlined),
      title: Text(uiText('Обновить папки из MAX')),
      onTap: _busy ? null : _refresh,
    );
  }
}

String _filterLabel(FolderFilter filter) => switch (filter) {
  FolderFilter.personal => uiText('Личные чаты'),
  FolderFilter.group => uiText('Группы'),
  FolderFilter.channel => uiText('Каналы'),
  FolderFilter.unread => uiText('Непрочитанные'),
  FolderFilter.read => uiText('Прочитанные'),
  FolderFilter.muted => uiText('Без звука'),
  FolderFilter.audible => uiText('Со звуком'),
  FolderFilter.pinned => uiText('Закреплённые чаты'),
};

class _FolderEditor extends ConsumerStatefulWidget {
  const _FolderEditor({required this.owner, this.folder});

  final int owner;
  final ChatFolder? folder;

  @override
  ConsumerState<_FolderEditor> createState() => _FolderEditorState();
}

class _FolderEditorState extends ConsumerState<_FolderEditor> {
  late String _name = widget.folder?.name ?? '';
  late final _selected = <int>{...?widget.folder?.chatIds};
  late final _filters = <FolderFilter>{...?widget.folder?.filters};
  late final _excluded = <int>{...?widget.folder?.excluded};

  bool _checked(MaxChat chat) =>
      _selected.contains(chat.id) ||
      (!_excluded.contains(chat.id) && ChatFolder.automatic(_filters, chat));

  void _select(MaxChat chat, bool checked) {
    final automatic = ChatFolder.automatic(_filters, chat);
    if (checked) {
      _excluded.remove(chat.id);
      if (!automatic) _selected.add(chat.id);
    } else {
      _selected.remove(chat.id);
      if (automatic) _excluded.add(chat.id);
    }
  }

  String _query = '';
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    if (_saving || ref.read(maxClientProvider).myProfileId != widget.owner) {
      return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(folderStoreProvider.notifier)
          .save(
            id: widget.folder?.id,
            name: _name,
            chatIds: _selected,
            filters: _filters,
            excluded: _filters.isEmpty ? const {} : _excluded,
          );
      if (mounted) Navigator.of(context).pop();
    } on FormatException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = uiText("Не удалось сохранить папку. Попробуйте ещё раз.");
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _title(MaxChat chat) {
    if (chat.isSaved) return uiText("Избранное");
    final name = chat.title?.trim();
    return name == null || name.isEmpty ? uiText("Чат {0}", [chat.id]) : name;
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(maxClientProvider).myProfileId != widget.owner) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(uiText("Аккаунт изменился"))),
      );
    }
    final chats = ref.watch(chatsListProvider);
    final selectedCount =
        _filters.isEmpty
            ? _selected.length
            : chats.valueOrNull
                ?.where((c) => !c.isHidden && !c.isArchived && _checked(c))
                .length;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.folder == null
              ? uiText("Новая папка")
              : uiText("Изменить папку"),
        ),
        actions: [
          TextButton(
            onPressed: _saving || _name.trim().isEmpty ? null : _save,
            child: Text(uiText("Готово")),
          ),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      initialValue: widget.folder?.name,
                      enabled: !_saving,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        labelText: uiText("Название папки"),
                        prefixIcon: const Icon(Icons.folder_outlined),
                        errorText: _error,
                        errorMaxLines: 3,
                      ),
                      onChanged:
                          (v) => setState(() {
                            _name = v;
                            _error = null;
                          }),
                    ),
                    const SizedBox(height: 20),
                    if (Theme.of(context).platform == TargetPlatform.windows ||
                        _filters.isNotEmpty)
                      ExpansionTile(
                        initiallyExpanded: _filters.isNotEmpty,
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(bottom: 14),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        title: Text(uiText("Автофильтры")),
                        leading: const Icon(Icons.filter_alt_outlined),
                        children: [
                          Text(
                            uiText(
                              "Выберите типы чатов и условия. Отдельные чаты можно добавить или убрать вручную.",
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final rule in FolderFilter.values)
                                FilterChip(
                                  key: ValueKey('folderFilter/${rule.name}'),
                                  label: Text(_filterLabel(rule)),
                                  selected: _filters.contains(rule),
                                  onSelected:
                                      _saving
                                          ? null
                                          : (on) => setState(() {
                                            if (on) {
                                              _filters.remove(rule.opposite);
                                              _filters.add(rule);
                                            } else {
                                              _filters.remove(rule);
                                            }
                                          }),
                                ),
                            ],
                          ),
                        ],
                      ),
                    Text(
                      uiText("Выбрано чатов — {0}", [selectedCount ?? '…']),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      decoration: InputDecoration(
                        hintText: uiText("Поиск чатов"),
                        prefixIcon: Icon(Icons.search_rounded),
                      ),
                      onChanged:
                          (v) =>
                              setState(() => _query = v.trim().toLowerCase()),
                    ),
                  ],
                ),
              ),
            ),
            chats.when(
              loading:
                  () => const SliverToBoxAdapter(
                    child: LinearProgressIndicator(),
                  ),
              error:
                  (_, __) => SliverToBoxAdapter(
                    child: TextButton(
                      onPressed: () => ref.invalidate(chatsListProvider),
                      child: Text(uiText("Загрузить чаты ещё раз")),
                    ),
                  ),
              data: (items) {
                final visible =
                    items
                        .where(
                          (c) =>
                              !c.isHidden &&
                              !c.isArchived &&
                              _title(c).toLowerCase().contains(_query),
                        )
                        .toList();
                if (visible.isEmpty) {
                  return SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          _query.isEmpty
                              ? uiText("Список чатов пуст")
                              : uiText("Чаты не найдены"),
                        ),
                      ),
                    ),
                  );
                }
                return SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (_, index) {
                    final chat = visible[index];
                    final name = _title(chat);
                    return CheckboxListTile(
                      key: ValueKey(chat.id),
                      value: _checked(chat),
                      secondary: MaxAvatar(
                        name: name,
                        seed: chat.id,
                        radius: 21,
                      ),
                      title: Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged:
                          _saving
                              ? null
                              : (checked) => setState(
                                () => _select(chat, checked == true),
                              ),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
