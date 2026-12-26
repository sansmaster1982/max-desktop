import 'package:maxim_messenger/l10n/strings.dart';

import '../../../core/errors.dart';
import 'chat_preview.dart';

const forwardLabel = 'Пересланное сообщение';
const protectedForwardLabel = '🔒 Dark Message';

/// Only the outer message carries the destination. The source is a server
/// reference, never the displayed text, an upload token or a local file.
class ForwardMessageRequest {
  const ForwardMessageRequest({
    required this.sourceChatId,
    required this.messageId,
    required this.cid,
    this.chatId,
    this.peerUserId,
  });

  final int sourceChatId;
  final int messageId;
  final int cid;
  final int? chatId;
  final int? peerUserId;

  Map<String, Object?> toPayload() {
    if ((chatId == null) == (peerUserId == null) ||
        chatId == 0 ||
        peerUserId != null && peerUserId! <= 0 ||
        messageId == 0 ||
        cid <= 0) {
      throw MaxError(uiText("Не удалось определить адрес пересылки."));
    }
    return {
      if (chatId != null) 'chatId': chatId else 'userId': peerUserId,
      'message': {
        'cid': cid,
        'text': '',
        'link': {
          'type': 'FORWARD',
          'chatId': sourceChatId,
          'messageId': messageId,
        },
      },
      'notify': true,
    };
  }

  /// MAX can acknowledge just the outer IDs before the full push arrives.
  /// Any extra identity fields must agree with this particular request.
  Map confirmedMessage(Map result, {required int owner, int? expectedChat}) {
    final unknown = MaxError(
      uiText("MAX не подтвердил пересылку. Проверьте чат перед повтором."),
    );
    final destination = result['chatId'];
    final message = result['message'];
    final chat = result['chat'];
    bool differs(Map row, String key, int expected) =>
        row.containsKey(key) && (row[key] is! int || row[key] != expected);
    if (result['error'] != null ||
        destination is! int ||
        expectedChat != null && destination != expectedChat ||
        chatId != null && destination != chatId ||
        (destination == 0) != (peerUserId == owner) ||
        chat is Map && differs(chat, 'id', destination) ||
        message is! Map ||
        message['id'] is! int ||
        message['id'] == 0 ||
        message['id'] == messageId ||
        differs(message, 'chatId', destination) ||
        differs(message, 'sender', owner) ||
        differs(message, 'cid', cid)) {
      throw unknown;
    }
    final link = message['link'];
    if (link != null) {
      if (link is! Map ||
          link['type'] != 'FORWARD' ||
          differs(link, 'chatId', sourceChatId) ||
          differs(link, 'messageId', messageId)) {
        throw unknown;
      }
      final nested = link['message'];
      if (nested != null &&
          (nested is! Map ||
              differs(nested, 'id', messageId) ||
              differs(nested, 'chatId', sourceChatId))) {
        throw unknown;
      }
    }
    return message;
  }
}

/// A single confirmed FORWARD level is display-only. Never follow its links,
/// take a sender from it or import its download URLs into the outer message.
String? forwardCaption(Map message) {
  final link = message['link'];
  if (link is! Map || link['type'] != 'FORWARD') return null;
  final source = link['message'];
  if (source is! Map ||
      link['chatId'] is! int ||
      link.containsKey('postId') ||
      source['id'] is! int ||
      source['id'] == 0 ||
      source['link'] != null ||
      link.containsKey('messageId') && link['messageId'] != source['id'] ||
      source.containsKey('chatId') && source['chatId'] != link['chatId'] ||
      !const {'USER', 'CHANNEL', 'CHANNEL_ADMIN'}.contains(source['type']) ||
      source['deleted'] == true ||
      source['hidden'] == true ||
      !const {null, 'EDITED'}.contains(source['status'])) {
    return forwardLabel;
  }
  final files = source['attaches'] ?? source['attachments'];
  if (files != null && (files is! List || files.any((f) => f is! Map))) {
    return forwardLabel;
  }
  final body = chatPreview(source['text'], files);
  if (body == protectedForwardLabel) return protectedForwardLabel;
  if (body.isEmpty) return forwardLabel;
  return '$forwardLabel\n$body';
}
