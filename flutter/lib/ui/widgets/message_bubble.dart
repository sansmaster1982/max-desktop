import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/message.dart';
import '../../state/dark_chat.dart';
import 'attach_preview.dart';
import 'dark_reader.dart';
import 'media_player.dart' show AttachmentContextMenu, VideoLinks;

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.dark,
    this.onRetry,
    this.onFileMenu,
    this.videoLinks,
    this.chatId,
    this.messageServerId,
  });
  final MaxMessage message;
  final DarkChat? dark;

  /// Колбэк по тапу на статус-иконку failed-сообщения. Если null — иконка не
  /// кликабельная.
  final VoidCallback? onRetry;
  final AttachmentContextMenu? onFileMenu;
  final VideoLinks? videoLinks;

  /// id чата — нужен для AttachPreview (запрос download URL).
  final int? chatId;

  /// Серверный id сообщения для download endpoint. Если null, attach
  /// без локального пути не сможет начать скачиваться.
  final int? messageServerId;

  @override
  Widget build(BuildContext context) {
    final isOut = message.direction == MessageDirection.outgoing;
    final scheme = Theme.of(context).colorScheme;
    final night = scheme.brightness == Brightness.dark;
    final bg =
        isOut
            ? (night ? const Color(0xff285581) : const Color(0xffeaf9ff))
            : (night ? const Color(0xff2c2d35) : Colors.white);
    final fg = scheme.onSurface;
    final time = DateTime.fromMillisecondsSinceEpoch(message.timeMs);
    final hasReply = message.replyToId != null;
    final packet = isDarkText(message.text);
    final held = message.status == MessageStatus.held;
    final isFailed = message.status == MessageStatus.failed || held;
    final metaColor =
        isOut
            ? (night ? const Color(0xffc2e4ff) : const Color(0xff245f87))
            : (night ? const Color(0xffb5bac6) : const Color(0xff606c7b));
    final statusColor = isFailed ? scheme.error : metaColor;
    final statusIcon = Icon(
      _statusIcon(message.status),
      semanticLabel: switch (message.status) {
        MessageStatus.pending => uiText("Отправляется"),
        MessageStatus.sent => uiText("Отправлено"),
        MessageStatus.delivered => uiText("Доставлено"),
        MessageStatus.read => uiText("Прочитано"),
        MessageStatus.failed => uiText("Ошибка отправки"),
        MessageStatus.rejected => uiText("Отклонено"),
        MessageStatus.held => uiText("Отправка приостановлена"),
      },
      size: 14,
      color: statusColor,
    );
    final footer = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          DateFormat.Hm().format(time),
          style: TextStyle(fontSize: 11, color: metaColor),
        ),
        if (message.editedAtMs != null) ...[
          const SizedBox(width: 4),
          Text(
            uiText("изм."),
            style: TextStyle(
              fontSize: 10,
              color: metaColor,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
        if (isOut) ...[
          const SizedBox(width: 4),
          if (isFailed && onRetry != null)
            InkWell(
              onTap: onRetry,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    statusIcon,
                    const SizedBox(width: 2),
                    Text(
                      held ? uiText("отправить…") : uiText("повторить"),
                      style: TextStyle(fontSize: 11, color: statusColor),
                    ),
                  ],
                ),
              ),
            )
          else
            statusIcon,
        ],
      ],
    );
    final plain =
        !packet &&
        !isFailed &&
        dark?.enabled != true &&
        !hasReply &&
        message.attaches.isEmpty &&
        message.text.isNotEmpty;
    final bodyStyle = TextStyle(color: fg, fontSize: 16, height: 1.28);
    return Align(
      alignment: isOut ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 2.5),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width * .78).clamp(
            0.0,
            Theme.of(context).platform == TargetPlatform.windows &&
                    message.hasAttaches &&
                    message.text.isEmpty
                ? 398.0
                : double.infinity,
          ),
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(14),
            topRight: const Radius.circular(14),
            bottomLeft: Radius.circular(isOut ? 14 : 4),
            bottomRight: Radius.circular(isOut ? 4 : 14),
          ),
        ),
        child:
            plain
                ? Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  alignment: WrapAlignment.end,
                  children: [Text(message.text, style: bodyStyle), footer],
                )
                : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (held)
                      Text(
                        uiText("Повторная отправка остановлена в Dark Message"),
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    if (hasReply) _replyBlock(fg),
                    if (message.attaches.isNotEmpty) _attachList(),
                    if (message.text.isNotEmpty) ...[
                      if (message.attaches.isNotEmpty)
                        const SizedBox(height: 4),
                      if (packet && dark?.unlocked == true)
                        DarkText(
                          key: ValueKey((dark!.revision, message.text)),
                          dark: dark!,
                          packet: message.text,
                          color: fg,
                          metaColor: metaColor,
                          footer: footer,
                        )
                      else if (packet && dark?.writable == true)
                        Semantics(
                          label: uiText("Открыть сообщение"),
                          button: true,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap:
                                () => showDarkReader(
                                  context,
                                  dark: dark!,
                                  packet: message.text,
                                ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(
                                '🔒 Dark Message',
                                style: TextStyle(color: fg),
                              ),
                            ),
                          ),
                        )
                      else if (packet)
                        Text('🔒 Dark Message', style: TextStyle(color: fg))
                      else ...[
                        if (dark?.enabled == true)
                          Text(
                            uiText("Без шифрования"),
                            style: TextStyle(fontSize: 11, color: scheme.error),
                          ),
                        Text(message.text, style: bodyStyle),
                      ],
                    ],
                    if (!packet || dark?.unlocked != true) ...[
                      const SizedBox(height: 2),
                      footer,
                    ],
                  ],
                ),
      ),
    );
  }

  Widget _attachList() {
    final cId = chatId ?? message.chatId;
    final items = <Widget>[];
    for (var i = 0; i < message.attaches.length; i++) {
      if (i > 0) items.add(const SizedBox(height: 4));
      final file = message.attaches[i];
      if (dark != null && isDarkFile(file)) {
        items.add(
          DarkAttachment(
            key: ValueKey((
              dark!.revision,
              cId,
              messageServerId ?? message.id,
              file.rowId,
              file.fileId,
              file.fileName,
              i,
            )),
            dark: dark!,
            onFileMenu: onFileMenu,
            attach: file,
            chatId: cId,
            messageId: messageServerId ?? message.id,
          ),
        );
      } else {
        items.add(
          AttachPreview(
            onFileMenu: onFileMenu,
            attach: file,
            album: message.attaches,
            videoLinks: videoLinks,
            chatId: cId,
            messageServerId: messageServerId ?? message.id,
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: items,
    );
  }

  Widget _replyBlock(Color fg) {
    final preview = darkMessagePreview(message.replyToPreview?.trim() ?? '');
    final label =
        preview.isEmpty
            ? uiText("Сообщение")
            : preview.length > 80
            ? '${preview.substring(0, 80)}...'
            : preview;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: fg.withValues(alpha: 0.6), width: 3),
        ),
      ),
      child: Text(
        label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          color: fg.withValues(alpha: 0.8),
          fontStyle: FontStyle.italic,
        ),
      ),
    );
  }

  static IconData _statusIcon(MessageStatus s) {
    switch (s) {
      case MessageStatus.pending:
        return Icons.schedule;
      case MessageStatus.sent:
        return Icons.check;
      case MessageStatus.delivered:
        return Icons.done_all;
      case MessageStatus.read:
        return Icons.done_all;
      case MessageStatus.failed:
        return Icons.error_outline;
      case MessageStatus.held:
        return Icons.pause_circle_outline;
      case MessageStatus.rejected:
        // Сервер отверг навсегда (например получатель не найден) — не повтор.
        return Icons.block;
    }
  }
}
