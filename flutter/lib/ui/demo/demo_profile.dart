import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/dark_message.dart';
import '../../data/max/models/message.dart';
import '../../l10n/strings.dart';
import 'demo_attachment.dart';

class DemoChat {
  DemoChat._(this.id, this.title, {this.group = false, int unread = 0})
    : _unread = unread;

  final int id;
  final String title;
  final bool group;
  int _unread;
  bool _protected = false;
  bool _hidePreview = false;
  final _messages = <MaxMessage>[];

  int get unread => _unread;
  bool get protected => _protected;
  List<MaxMessage> get messages => UnmodifiableListView(_messages);
  DateTime get time =>
      DateTime.fromMillisecondsSinceEpoch(_messages.last.timeMs);
  String get preview =>
      _protected || _hidePreview ? DemoProfile._hidden : _messages.last.text;
}

/// Owned by one help route. No account, storage, transport or outbox is used.
class DemoProfile extends ChangeNotifier {
  DemoProfile() {
    final now = DateTime.now();
    void seed(DemoChat chat, int minutes, List<(bool, String)> lines) {
      for (final (index, line) in lines.indexed) {
        chat._messages.add(
          MaxMessage(
            id: _nextId++,
            chatId: chat.id,
            text: line.$2,
            timeMs:
                now
                    .subtract(Duration(minutes: minutes - index))
                    .millisecondsSinceEpoch,
            direction:
                line.$1 ? MessageDirection.outgoing : MessageDirection.incoming,
            status: MessageStatus.read,
          ),
        );
      }
      _chats.add(chat);
    }

    seed(DemoChat._(1, uiText('Семья'), group: true, unread: 1), 5, [
      (false, uiText('Встречаемся у озера в субботу?')),
      (true, uiText('Да, я возьму термос.')),
      (false, uiText('Тогда я испеку пирог!')),
    ]);
    seed(DemoChat._(2, uiText('Анна'), unread: 2), 25, [
      (false, uiText('Спасибо за фотографии!')),
      (false, uiText('Как здорово, что все собрались.')),
    ]);
    seed(DemoChat._(3, uiText('Михаил')), 80, [
      (false, uiText('Я нашёл твои очки на веранде.')),
      (true, uiText('Спасибо! Заберу вечером.')),
    ]);
    seed(DemoChat._(4, uiText('Книжный клуб'), group: true), 122, [
      (false, uiText('Обсудим книгу в четверг в шесть?')),
      (true, uiText('Буду. Принесу ещё один экземпляр.')),
    ]);
  }

  final _chats = <DemoChat>[];
  final _attachments = Map<MaxMessage, DemoAttachment>.identity();
  int _attachmentBytes = 0;
  int _nextId = 1;
  bool _closed = false;
  bool _locked = false;
  bool get locked => _locked;
  List<DemoChat> get chats => UnmodifiableListView(_chats);

  // Each practice chat gets its own temporary password. The eye control
  // changes visibility only. It is not an account lock or an authentication step.
  final _passwords = <int, String>{};
  final _readable = <int, String>{};
  static const _hidden = '🔒 Dark Message';
  bool isProtected(MaxMessage message) => _readable.containsKey(message.id);
  DemoAttachment? attachmentFor(MaxMessage message) {
    final item = _attachments[message];
    if (item == null ||
        _chats.any((chat) => chat.id == message.chatId && chat.protected)) {
      return null;
    }
    return item;
  }

  MaxMessage display(MaxMessage message) {
    if (_attachments.containsKey(message) && attachmentFor(message) == null) {
      return message.copyWith(
        text: uiText(
          'В учебном режиме Dark Message доступен только для текста.',
        ),
      );
    }
    final plain = _readable[message.id];
    if (plain == null) return message;
    return message.copyWith(text: _locked ? _hidden : plain);
  }

  void markRead(DemoChat chat) {
    if (_closed || chat._unread == 0) return;
    chat._unread = 0;
    notifyListeners();
  }

  void setProtected(DemoChat chat, bool enabled) {
    if (_closed || chat._protected == enabled) return;
    chat._protected = enabled;
    notifyListeners();
  }

  void setLocked(bool value) {
    if (_closed || _locked == value) return;
    _locked = value;
    notifyListeners();
  }

  Future<void> send(DemoChat chat, String text, {MaxMessage? replyTo}) async {
    if (_closed || text.trim().isEmpty || !_chats.contains(chat)) return;
    final protect = chat.protected;
    final id = _nextId++;
    final body = await _encode(chat, id, text.trim(), protect);
    if (_closed) return;
    _append(chat, id, body, protect: protect, replyTo: replyTo);
  }

  /// Takes ownership on success. Forwarded copies share the same local bytes.
  bool sendAttachment(
    DemoChat chat,
    DemoAttachment item, {
    MaxMessage? replyTo,
  }) {
    if (_closed ||
        chat.protected ||
        !_chats.contains(chat) ||
        (replyTo != null &&
            (isProtected(replyTo) || !chat._messages.contains(replyTo)))) {
      return false;
    }
    DemoAttachment.validateSize(item.bytes.length);
    if (!_attachments.containsValue(item)) {
      if (_attachmentBytes + item.bytes.length > 24 * 1024 * 1024) {
        throw DemoAttachmentError(
          uiText(
            'Лимит вложений за один сеанс — 24 МБ. Выберите файл поменьше или откройте учебный профиль заново.',
          ),
        );
      }
      _attachmentBytes += item.bytes.length;
    }
    _append(
      chat,
      _nextId++,
      item.name,
      protect: false,
      replyTo: replyTo,
      item: item,
    );
    return true;
  }

  void _append(
    DemoChat chat,
    int id,
    String body, {
    required bool protect,
    MaxMessage? replyTo,
    DemoAttachment? item,
  }) {
    chat._hidePreview = protect;
    final message = MaxMessage(
      chatId: chat.id,
      id: id,
      text: body,
      timeMs: DateTime.now().millisecondsSinceEpoch,
      direction: MessageDirection.outgoing,
      replyToId: replyTo?.id,
      // Do not duplicate a file name into a later reply, which can remain
      // visible after the attachment itself is hidden by Dark Message.
      replyToPreview:
          replyTo != null && isProtected(replyTo)
              ? _hidden
              : _attachments[replyTo]?.isVoice == false
              ? uiText('Файл')
              : replyTo?.text,
    );
    if (item != null) _attachments[message] = item;
    chat._messages.add(message);
    _chats.remove(chat);
    _chats.insert(0, chat);
    notifyListeners();
  }

  Future<void> edit(DemoChat chat, MaxMessage message, String text) async {
    if (_closed ||
        text.trim().isEmpty ||
        message.direction != MessageDirection.outgoing) {
      return;
    }
    final index = chat._messages.indexWhere((m) => m.id == message.id);
    if (index < 0) return;
    final current = chat._messages[index];
    if (_attachments.containsKey(current)) return;
    final protect = isProtected(current);
    if (protect && locked) return;
    final body = await _encode(chat, current.id!, text.trim(), protect);
    if (_closed) return;
    chat._messages[index] = current.copyWith(
      text: body,
      editedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    notifyListeners();
  }

  Future<void> forward(DemoChat target, MaxMessage message) async {
    if (_attachments.containsKey(message)) {
      final attachment = attachmentFor(message);
      if (attachment != null) sendAttachment(target, attachment);
      return;
    }
    if (isProtected(message) && (locked || !target.protected)) return;
    await send(target, display(message).text);
  }

  Future<String> _encode(
    DemoChat chat,
    int id,
    String text,
    bool protect,
  ) async {
    if (!protect) return text;
    final password = _passwords.putIfAbsent(chat.id, () {
      final random = Random.secure();
      return base64UrlEncode(List.generate(32, (_) => random.nextInt(256)));
    });
    final packet = await DarkMessage.encryptText(text, password);
    if (_closed) return '';
    final opened = await DarkMessage.decryptText(packet, password);
    if (!_closed) _readable[id] = opened;
    return packet;
  }

  @override
  void dispose() {
    _closed = true;
    for (final item in _attachments.values.toSet()) {
      item.dispose();
    }
    _attachments.clear();
    _attachmentBytes = 0;
    _readable.clear();
    _passwords.clear();
    for (final chat in _chats) {
      chat._messages.clear();
    }
    _chats.clear();
    super.dispose();
  }
}
