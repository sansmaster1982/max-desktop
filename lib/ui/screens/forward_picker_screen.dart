import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/chat.dart';
import '../../state/chats_controller.dart';
import '../../state/dark_chat.dart';
import '../../state/providers.dart';

/// Экран выбора чата для пересылки.
class ForwardPickerScreen extends ConsumerStatefulWidget {
  const ForwardPickerScreen({
    super.key,
    required this.messageId,
    this.attachmentCount = 0,
    required this.sourceChatId,
    required this.sourceRevision,
  }) : share = null,
       messageIds = null;

  ForwardPickerScreen.multiple({
    super.key,
    required List<int> messageIds,
    this.attachmentCount = 0,
    required this.sourceChatId,
    required this.sourceRevision,
  }) : share = null,
       messageId = 0,
       messageIds = List<int>.unmodifiable({...messageIds});

  const ForwardPickerScreen.share({
    super.key,
    this.sourceChatId = 0,
    required Future<bool> Function(BuildContext, WidgetRef, MaxChat, String)
    onShare,
  }) : share = onShare,
       attachmentCount = 0,
       messageId = 0,
       messageIds = null,
       sourceRevision = const Object();
  final Future<bool> Function(BuildContext, WidgetRef, MaxChat, String)? share;
  final int messageId;
  final int attachmentCount;
  final List<int>? messageIds;
  final int sourceChatId;
  final Object sourceRevision;

  @override
  ConsumerState<ForwardPickerScreen> createState() =>
      _ForwardPickerScreenState();
}

class _ForwardPickerScreenState extends ConsumerState<ForwardPickerScreen> {
  String _query = '';
  int? _sendingTo;

  static String _name(MaxChat chat) =>
      chat.isSaved
          ? uiText("Избранное")
          : chat.title ?? uiText("Чат {0}", [chat.id]);

  @override
  Widget build(BuildContext context) {
    final chatsAsync = ref.watch(chatsListProvider);
    return PopScope(
      canPop: _sendingTo == null,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.share != null
                ? widget.sourceChatId != 0
                    ? uiText("Переслать в другой чат")
                    : uiText("Отправить в чат")
                : uiText("Переслать в"),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: TextField(
                onChanged:
                    (v) => setState(() => _query = v.trim().toLowerCase()),
                decoration: InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: uiText("Поиск чата"),
                ),
              ),
            ),
          ),
        ),
        body: chatsAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error:
              (e, _) =>
                  Center(child: Text(uiText("Не удалось загрузить чаты."))),
          data: (chats) {
            final matches = chats.where(
              (chat) =>
                  !chat.isHidden &&
                  (widget.share == null ||
                      widget.sourceChatId == 0 ||
                      chat.id != widget.sourceChatId) &&
                  _name(chat).toLowerCase().contains(_query),
            );
            final visible = [
              ...matches.where((c) => c.isSaved),
              ...matches.where((c) => !c.isSaved),
            ];
            if (visible.isEmpty) {
              return Center(child: Text(uiText("Ничего не найдено")));
            }
            return ListView.separated(
              itemCount: visible.length,
              separatorBuilder: (_, __) => const Divider(height: 0, indent: 72),
              itemBuilder: (_, i) {
                final c = visible[i];
                return _ForwardTile(
                  chat: c,
                  title: _name(c),
                  disabled: _sendingTo != null,
                  busy: _sendingTo == c.id,
                  onPicked: () => _forwardTo(c),
                );
              },
            );
          },
        ),
      ),
    );
  }

  Future<void> _forwardTo(MaxChat c) async {
    if (_sendingTo != null) return;
    FocusScope.of(context).unfocus();
    setState(() => _sendingTo = c.id);
    final messenger = ScaffoldMessenger.of(context);
    final route = ModalRoute.of(context)!;
    final selection = widget;
    final ids = selection.messageIds ?? [selection.messageId];
    var attempted = false;
    var delivered = 0;

    void closePicker() {
      if (route.isCurrent) {
        route.navigator?.pop();
      } else if (route.isActive) {
        // A call or another screen may have covered the picker during a write.
        route.navigator?.removeRoute(route);
      }
    }

    try {
      final share = selection.share;
      if (share != null) {
        if (await share(context, ref, c, _name(c)) && mounted) {
          if (route.isCurrent) {
            Navigator.of(context).pop(c);
          } else if (route.isActive) {
            route.navigator?.removeRoute(route);
          }
        }
        return;
      }
      if (ids.isEmpty || ids.contains(0)) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(uiText("Пересылка этого сообщения недоступна.")),
          ),
        );
        return;
      }
      final target = ref.read(darkChatProvider(c.id));
      final source = ref.read(darkChatProvider(selection.sourceChatId));
      await target.ready;
      if (!mounted) return;
      final revision = target.revision;
      bool current() =>
          mounted &&
          source.current(selection.sourceRevision) &&
          target.current(revision) &&
          source.writable &&
          target.writable &&
          !source.enabled &&
          !target.enabled &&
          route.isCurrent;
      if (!current()) {
        throw DarkChatError(
          uiText("Пересылка недоступна для защищённых чатов."),
        );
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              scrollable: true,
              title: Text(
                ids.length == 1
                    ? uiText("Переслать сообщение?")
                    : uiText("Переслать выбранные сообщения ({0})?", [
                      ids.length,
                    ]),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_name(c)),
                  if (selection.attachmentCount > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        uiText(
                          "Вместе с сообщениями будут пересланы все вложения ({0}).",
                          [selection.attachmentCount],
                        ),
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(uiText("Отмена")),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(uiText("Переслать")),
                ),
              ],
            ),
      );
      if (!mounted || confirmed != true) return;
      final repo = await ref.read(messagesRepositoryProvider.future);
      for (final id in ids) {
        if (!current()) {
          throw DarkChatError(
            uiText("Настройки чата изменились. Пересылка отменена."),
          );
        }
        attempted = true;
        await repo.forwardMessage(
          sourceChatId: selection.sourceChatId,
          messageId: id,
          targetChatId: c.id,
          current: current,
        );
        delivered++;
      }
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(uiText("Переслано в «{0}»", [_name(c)]))),
      );
      closePicker();
    } catch (e) {
      if (!mounted) return;
      if (attempted && selection.messageIds != null) {
        // An unconfirmed write may still arrive. Never offer to replay the batch.
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              uiText(
                "Пересылка остановлена. Подтверждено {0} из {1}. Проверьте чат перед повтором.",
                [delivered, ids.length],
              ),
            ),
          ),
        );
        closePicker();
        return;
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e is DarkChatError
                ? e.message
                : selection.share != null
                ? uiText("Не удалось отправить сообщение.")
                : uiText(
                  "MAX не подтвердил пересылку. Проверьте чат перед повтором.",
                ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _sendingTo = null);
    }
  }
}

class _ForwardTile extends StatelessWidget {
  const _ForwardTile({
    required this.chat,
    required this.onPicked,
    required this.disabled,
    required this.title,
    required this.busy,
  });
  final MaxChat chat;
  final VoidCallback onPicked;
  final bool disabled;
  final String title;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: disabled ? null : onPicked,
      leading: CircleAvatar(
        child:
            chat.isSaved
                ? const Icon(Icons.bookmark_border_rounded)
                : Text(
                  (chat.title?.isNotEmpty ?? false)
                      ? chat.title!.characters.first.toUpperCase()
                      : '?',
                ),
      ),
      title: Text(title),
      subtitle:
          chat.lastMessagePreview == null
              ? null
              : Text(
                darkMessagePreview(chat.lastMessagePreview!),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
      trailing:
          busy
              ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : const Icon(Icons.chevron_right),
    );
  }
}
