import 'package:maxim_messenger/l10n/strings.dart';

import 'attach.dart';
import 'upload_input.dart';
import 'wire_int.dart';

const _darkLabel = '🔒 Dark Message';
const _savedWelcome = 'welcome.saved.dialog.message';
final _packet = RegExp(r'^AQ[E-H][A-Za-z0-9+/_-]+={0,2}$');

bool isDarkText(String text) {
  if (text.length < 62 || text.length > 8192) return false;
  final compact = text.replaceAll(RegExp(r'\s+'), '');
  return compact.length >= 62 &&
      compact.length <= 4096 &&
      _packet.hasMatch(compact);
}

String? _kind(Object? raw) {
  if (raw is MaxAttach) return raw.type.protocolName;
  if (raw is UploadInput) return raw.type.protocolName;
  if (raw is! Map) return null;
  final type = raw['_type'] ?? raw['type'];
  if (type is! String) return null;
  final key = type.toUpperCase();
  return key == 'VIDEO' && maxWireInt(raw['videoType']) == 1
      ? 'VIDEO_MSG'
      : key;
}

/// Do not pass service events to MaxAttach.fromServer: its fallback is FILE.
bool isDisplayMedia(Object? raw) {
  final kind = _kind(raw);
  return MaxAttachType.values.any((type) => type.protocolName == kind);
}

bool isServiceOnly(Object? text, Object? attachments) =>
    (text == null || text is String && text.trim().isEmpty) &&
    attachments is List &&
    attachments.isNotEmpty &&
    attachments.every((a) => _kind(a) == 'CONTROL');

/// Keep the server's wording only for confirmed system events. A shortMessage,
/// file name or arbitrary map is not a trustworthy substitute.
String? _systemMessage(Object? raw) {
  if (raw is! Map || raw['_type'] != 'CONTROL') return null;
  final nested = raw['content'];
  if (nested != null && nested is! Map) return null;
  final content = nested is Map ? nested : raw;
  if ((raw['event'] ?? content['event']) != 'system' ||
      content.containsKey('event') && content['event'] != 'system' ||
      content.containsKey('shortMessage') &&
          content['shortMessage'] is! String) {
    return null;
  }
  final message = content['message'];
  if (message is! String || message.trim().isEmpty) return null;
  return message.trim();
}

final _joined = RegExp(
  r'^Теперь\s+в\s+(?:MAX|МАКС)[!.]?'
  r'(?:\s+(?:[\u{1F300}-\u{1FAFF}\u2600-\u27BF]\uFE0F?[\u{1F3FB}-\u{1F3FF}]?\s*)?'
  r'Напишите\s+что[-‑]нибудь[.!…]?)?$',
  caseSensitive: false,
  unicode: true,
);

bool isContactJoinedNotice(Object? text, Object? attachments) {
  if (!isServiceOnly(text, attachments) ||
      attachments is! List ||
      attachments.length != 1) {
    return false;
  }
  final message = _systemMessage(attachments.single);
  return message != null && _joined.hasMatch(message);
}

bool _darkFile(Object? raw) {
  bool matches(Object? name) =>
      name is String && name.toLowerCase().endsWith('.darkm');
  if (raw is MaxAttach) return matches(raw.fileName);
  if (raw is UploadInput) return matches(raw.fileName);
  return raw is Map && (matches(raw['name']) || matches(raw['fileName']));
}

String _serviceCaption(Object? raw) {
  final message = _systemMessage(raw);
  if (message == _savedWelcome) {
    return uiText("Здесь можно сохранять сообщения и файлы.");
  }
  if (message != null) return isDarkText(message) ? _darkLabel : message;
  return switch (raw is Map ? raw['event'] : null) {
    'add' => uiText("Добавлены участники"),
    'remove' => uiText("Участник удалён из чата"),
    'leave' => uiText("Участник покинул чат"),
    'joinByLink' => uiText("Участник присоединился по ссылке"),
    'title' => uiText("Название чата изменено"),
    'icon' => uiText("Фото чата изменено"),
    _ => uiText("Системное сообщение"),
  };
}

/// One preview format for sync, history, push and outgoing attachments.
/// Never expose file names, URLs, tokens, or machine-readable attachment data.
String chatPreview(Object? text, Object? attachments) {
  final body = text is String ? text.trim() : '';
  final items = attachments is List ? attachments : const [];
  if (isDarkText(body) || items.any(_darkFile)) return _darkLabel;
  if (body == _savedWelcome && _systemMessage(items.firstOrNull) != null) {
    return _serviceCaption(items.first);
  }
  if (body.isNotEmpty) return body;
  if (items.isEmpty) return '';
  final item = items.where(isDisplayMedia).firstOrNull ?? items.first;
  return switch (_kind(item)) {
    'CONTROL' => _serviceCaption(item),
    'PHOTO' => uiText("Фото"),
    'VIDEO' => uiText("Видео"),
    'VIDEO_MSG' => uiText("Видеосообщение"),
    'AUDIO' => uiText("Голосовое сообщение"),
    'FILE' => uiText("Файл"),
    'STICKER' => uiText("Стикер"),
    'MUSIC' => uiText("Аудиозапись"),
    'CONTACT' => uiText("Контакт"),
    'LOCATION' => uiText("Геопозиция"),
    'CALL' => uiText("Звонок"),
    'SHARE' || 'LINK' => uiText("Ссылка"),
    'POLL' => uiText("Опрос"),
    'FORWARD' => uiText("Пересланное сообщение"),
    'INLINE_KEYBOARD' => uiText("Кнопки сообщения"),
    _ => uiText("Неподдерживаемое сообщение"),
  };
}
