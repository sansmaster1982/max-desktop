import '../local/database.dart';
import '../max/max_client.dart';
import '../max/models/chat.dart';
import '../max/models/contact.dart';

class ChatsRepository {
  ChatsRepository({required this.client, required this.db});

  final MaxClient client;
  final AppDatabase db;

  bool _needsName(MaxChat c) =>
      !c.nameLocked &&
      (c.title == null || c.title!.isEmpty || c.title == 'Чат ${c.id}');

  bool _needsContact(MaxChat c) =>
      c.peerUserId != null &&
      !c.isSaved &&
      !c.isGroup &&
      !c.isChannel &&
      (c.avatarUrl == null || _needsName(c));

  MaxChat _withContact(MaxChat c, MaxContact? contact) {
    if (contact == null) return c;
    final name = contact.name;
    return c.copyWith(
      title: _needsName(c) && name != null && name.isNotEmpty ? name : null,
      avatarUrl: c.avatarUrl ?? contact.avatarUrl,
    );
  }

  /// У подтверждённого диалога одной пустой локальной строки мало.
  /// Проверяем тип, обоих участников и служебные признаки по текущему LOGIN.
  Set<(int, int)> _emptyDialogs() {
    final rows = client.lastSyncedChats;
    final owner = client.myProfileId;
    final empty = <(int, int)>{};
    if (rows == null || owner == null || owner <= 0) return empty;
    for (final row in rows.whereType<Map>()) {
      final id = row['id'];
      final members = row['participants'];
      final options = row['options'];
      if (id is! int ||
          id == 0 ||
          (row['type'] ?? row['chatType']) != 'DIALOG' ||
          row['status'] != 'ACTIVE' ||
          row['lastMessage'] != null ||
          row['lastEventTime'] != null ||
          members is! Map ||
          members.length != 2 ||
          (options is Map && options['SERVICE_CHAT'] == true) ||
          (options is List && options.contains('SERVICE_CHAT'))) {
        continue;
      }
      final peers = members.keys.map((k) => int.tryParse(k.toString())).toSet();
      if (!peers.remove(owner) || peers.length != 1) continue;
      final peer = peers.single;
      if (peer != null && peer > 0) empty.add((id, peer));
    }
    return empty;
  }

  Future<List<MaxChat>> listLocal() async {
    final chats = await db.chats();
    Set<(int, int)>? empty;
    for (var i = 0; i < chats.length; i++) {
      final c = chats[i];
      if (!c.isEmptyDialog || c.serverChatId == null) continue;
      empty ??= _emptyDialogs();
      if (!empty.contains((c.serverChatId, c.peerUserId))) {
        chats[i] = c.copyWith(isEmptyDialog: false);
      }
    }
    if (!chats.any(_needsContact)) return chats;
    final people = {
      for (final person in await db.contacts()) person.id: person,
    };
    return [
      for (final c in chats)
        _needsContact(c) ? _withContact(c, people[c.peerUserId]) : c,
    ];
  }

  /// Numeric peer IDs and chat IDs belong to different namespaces.
  Future<int> localIdForPeer(int peerUserId, {String? displayName}) async {
    if (peerUserId <= 0 || peerUserId == client.myProfileId) {
      throw StateError('Недоступный контакт');
    }
    final known = await db.dialogsForPeer(peerUserId);
    if (known.length > 1) throw StateError('Несколько диалогов');
    final label = displayName?.trim();
    if (known.isNotEmpty) {
      final dialog = known.single;
      if (_needsName(dialog) && label != null && label.isNotEmpty) {
        await db.raw.update(
          'chats',
          {'title': label},
          where:
              "id = ? AND peer_user_id = ? AND name_locked = 0 AND is_hidden = 0 "
              "AND is_group = 0 AND is_channel = 0 AND (title IS NULL OR title = '' OR title = ?)",
          whereArgs: [dialog.id, peerUserId, 'Чат ${dialog.id}'],
        );
      }
      return dialog.id;
    }
    final id = await db.freeLocalId(peerUserId);
    final contact = await db.contact(peerUserId);
    await ensureExists(
      id,
      title:
          label != null && label.isNotEmpty
              ? label
              : contact?.name ?? contact?.phone,
      peerUserId: peerUserId,
    );
    return id;
  }

  Future<MaxChat?> get(int id) async {
    final chat = await db.chat(id);
    if (chat == null || !_needsContact(chat)) return chat;
    return _withContact(chat, await db.contact(chat.peerUserId!));
  }

  /// [peerUserId] != null ⇒ это диалог 1:1 (открыт из контакта). Тип приходит
  /// явно из навигации, без эвристики «id ∈ contacts» (она ломала бы группы).
  Future<void> ensureExists(
    int chatId, {
    String? title,
    int? peerUserId,
  }) async {
    final existing = await db.chat(chatId);
    if (existing == null) {
      await db.upsertChat(
        MaxChat(
          id: chatId,
          title: title ?? 'Чат $chatId',
          peerUserId: peerUserId,
        ),
      );
      return;
    }
    if (existing.isHidden ||
        (peerUserId != null &&
            (existing.isGroup || existing.peerUserId != peerUserId))) {
      throw StateError('Диалог изменился');
    }
    var updated = existing;
    if (title != null && (existing.title?.isEmpty ?? true)) {
      updated = updated.copyWith(title: title);
    }
    if (!identical(updated, existing)) {
      await db.upsertChat(updated);
    }
  }

  Future<void> markRead(int chatId) => db.resetUnread(chatId);
}
