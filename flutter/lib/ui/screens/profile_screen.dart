import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/chat.dart';
import '../../data/max/models/contact.dart';
import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import '../widgets/max_avatar.dart';
import 'calls_list_screen.dart';
import 'chat_search_screen.dart';
import 'media_gallery_screen.dart';

// Архивные диалоги отсутствуют в основном списке. При каждом изменении
// списка перечитываем также их флаги из той же локальной базы.
typedef _Profile = ({MaxChat chat, MaxContact? contact});

final _profileProvider = FutureProvider.autoDispose.family<_Profile?, int>((
  ref,
  id,
) async {
  final listed =
      ref
          .watch(chatsListProvider)
          .valueOrNull
          ?.where((c) => c.id == id)
          .firstOrNull;
  final db = await ref.watch(appDatabaseProvider.future);
  final chat = listed ?? await db.chat(id);
  if (chat == null || chat.isHidden) return null;
  final peer = chat.peerUserId;
  final contact =
      chat.isGroup || chat.isSaved || peer == null
          ? null
          : await db.contact(peer);
  return (chat: chat, contact: contact);
});

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key, required this.chatId, this.title});

  final int chatId;
  final String? title;

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  int get chatId => widget.chatId;
  bool _saving = false;

  Future<void> _save(Future<void> Function(ChatsListController) update) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await update(ref.read(chatsListProvider.notifier));
      if (mounted) await ref.read(_profileProvider(chatId).future);
    } catch (_) {
      if (!mounted) return;
      ref.invalidate(_profileProvider(chatId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(uiText("Не удалось сохранить настройки чата"))),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _search() async {
    final hit = await openChatSearch(context, ref, chatId);
    if (mounted && hit != null) Navigator.of(context).pop(hit);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = ref.watch(darkChatProvider(chatId));
    final profile = ref.watch(_profileProvider(chatId));
    return Scaffold(
      backgroundColor: scheme.surfaceContainerHighest,
      appBar: AppBar(title: Text(uiText("Профиль"))),
      body: profile.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (_, __) => Center(
              child: TextButton(
                onPressed: () => ref.invalidate(_profileProvider(chatId)),
                child: Text(uiText("Загрузить профиль ещё раз")),
              ),
            ),
        data: (data) {
          if (data == null) {
            return Center(child: Text(uiText("Чат недоступен")));
          }
          final chat = data.chat;
          final name =
              chat.isSaved
                  ? uiText("Избранное")
                  : [chat.title, data.contact?.name, widget.title]
                          .whereType<String>()
                          .map((s) => s.trim())
                          .where((s) => s.isNotEmpty && s != 'Чат $chatId')
                          .firstOrNull ??
                      uiText("Чат {0}", [chatId]);
          final phone = data.contact?.phone;
          final caller = chat.copyWith(title: name);
          final canSearch = dark.available && !dark.enabled;
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              Material(
                color: scheme.surface,
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(24),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    children: [
                      MaxAvatar(
                        name: name,
                        saved: chat.isSaved,
                        url: chat.avatarUrl,
                        radius: 52,
                        seed: chat.id,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        name,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (phone != null || chat.isGroup) ...[
                        const SizedBox(height: 4),
                        Text(
                          phone ?? uiText("Группа"),
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          _ActionTile(
                            icon: Icons.chat_bubble_outline,
                            label: uiText("Чат"),
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          if (!chat.isSaved)
                            _ActionTile(
                              icon: Icons.call_outlined,
                              label: uiText("Звонок"),
                              onTap:
                                  () => showMaxCall(
                                    context,
                                    chat: caller,
                                    video: false,
                                  ),
                            ),
                          if (!chat.isSaved)
                            _ActionTile(
                              icon: Icons.videocam_outlined,
                              label: uiText("Видео"),
                              onTap:
                                  () => showMaxCall(
                                    context,
                                    chat: caller,
                                    video: true,
                                  ),
                            ),
                          _ActionTile(
                            icon: Icons.search,
                            label: uiText("Поиск"),
                            onTap: canSearch ? _search : null,
                          ),
                        ],
                      ),
                      if (dark.enabled)
                        Text(
                          uiText("Поиск недоступен в Dark Message"),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ),
              _Group(
                children: [
                  if (!chat.isSaved)
                    ListTile(
                      leading: const Icon(Icons.drive_file_rename_outline),
                      title: Text(
                        chat.isGroup
                            ? uiText("Изменить название")
                            : uiText("Изменить имя"),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _editName(context, ref, name),
                    ),
                  ListTile(
                    leading: const Icon(Icons.collections_outlined),
                    title: Text(uiText("Медиа, файлы и ссылки")),
                    trailing: const Icon(Icons.chevron_right),
                    onTap:
                        () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => MediaGalleryScreen(chatId: chatId),
                          ),
                        ),
                  ),
                ],
              ),
              _Group(
                children: [
                  SwitchListTile(
                    secondary: Icon(
                      chat.isMuted
                          ? Icons.notifications_off_outlined
                          : Icons.notifications_outlined,
                    ),
                    title: Text(uiText("Уведомления")),
                    value: !chat.isMuted,
                    onChanged:
                        _saving
                            ? null
                            : (on) => _save((c) => c.toggleMute(chatId, !on)),
                  ),
                  ListTile(
                    leading: Icon(
                      chat.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                    ),
                    title: Text(
                      chat.isPinned
                          ? uiText("Открепить чат")
                          : uiText("Закрепить чат"),
                    ),
                    onTap:
                        _saving
                            ? null
                            : () => _save(
                              (c) => c.togglePin(chatId, !chat.isPinned),
                            ),
                  ),
                  ListTile(
                    leading: Icon(
                      chat.isArchived
                          ? Icons.unarchive_outlined
                          : Icons.archive_outlined,
                    ),
                    title: Text(
                      chat.isArchived
                          ? uiText("Вернуть из архива")
                          : uiText("Архивировать"),
                    ),
                    onTap:
                        _saving
                            ? null
                            : () => _save(
                              (c) => c.toggleArchive(chatId, !chat.isArchived),
                            ),
                  ),
                ],
              ),
              _Group(
                children: [
                  ListTile(
                    iconColor: scheme.error,
                    textColor: scheme.error,
                    leading: const Icon(Icons.delete_outline),
                    title: Text(uiText("Очистить историю")),
                    onTap: () => _confirmClear(context, ref),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmClear(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Очистить историю?")),
            content: Text(
              uiText(
                "Сообщения и вложения будут удалены только локально. На сервере останется как есть.",
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(uiText("Очистить")),
              ),
            ],
          ),
    );
    if (ok != true || !context.mounted) return;
    final db = await ref.read(appDatabaseProvider.future);
    await db.raw.delete('messages', where: 'chat_id = ?', whereArgs: [chatId]);
    await db.raw.delete(
      'attachments',
      where: 'chat_id = ?',
      whereArgs: [chatId],
    );
    if (context.mounted) {
      await ref
          .read(chatHistoryProvider(chatId).notifier)
          .showCachedHistory(limit: 0);
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(uiText("История очищена локально"))),
      );
    }
  }

  Future<void> _editName(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    var name = current;
    final newName = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(uiText("Название в списке чатов")),
            content: TextFormField(
              initialValue: current,
              onChanged: (value) => name = value,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: uiText("Имя")),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(name.trim()),
                child: Text(uiText("Сохранить")),
              ),
            ],
          ),
    );
    if (newName == null || newName.isEmpty || !context.mounted) return;
    final db = await ref.read(appDatabaseProvider.future);
    await db.setChatLocalName(chatId, newName);
    if (!context.mounted) return;
    await ref.read(chatsListProvider.notifier).refresh();
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Material(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ListTileTheme.merge(
          iconColor: scheme.primary,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, indent: 56, color: scheme.outlineVariant),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color =
        onTap == null ? Theme.of(context).disabledColor : scheme.primary;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            children: [
              Icon(icon, color: color, size: 26),
              const SizedBox(height: 5),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: color,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
