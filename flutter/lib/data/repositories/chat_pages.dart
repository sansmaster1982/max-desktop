part of 'messages_repository.dart';

/// A cursor belongs to a single confirmed LOGIN, even on reconnect to the
/// same account. The list and contact search share an in-flight page.
class _ChatPages {
  static const size = 40;
  Object? session;
  int? marker = 0;
  final seen = <int>{};
  final firstPageIds = <int>{};
  final pageIds = <int>{};
  Future<bool>? pending;
  Future<void>? restoring;
  bool retry = false;
  bool interrupted = false;

  void bind(Object login) {
    if (identical(login, session)) return;
    session = login;
    marker = 0;
    seen.clear();
    firstPageIds.clear();
    pageIds.clear();
    pending = null;
    restoring = null;
    retry = false;
    interrupted = false;
  }
}

extension ChatPages on MessagesRepository {
  /// A missing or empty LOGIN snapshot is not proof of an empty account.
  bool get canLoadMoreChats {
    if (_stopped || (client.myProfileId ?? 0) <= 0) return false;
    final session = client.callSession;
    if (session == null) return false;
    if (identical(session, _chatPages.session) && _chatPages.seen.isNotEmpty) {
      return _chatPages.marker != null;
    }
    final length = client.lastSyncedChats?.length ?? 0;
    return length == 0 || length >= _ChatPages.size;
  }

  /// Never delay the first screen or mark chats as read. Scroll, contact
  /// lookup and background restoration all share the same page cursor.
  Future<void> restoreLoginHistory() async {
    if (_stopped) return;
    final owner = client.myProfileId;
    final session = client.callSession;
    if (session == null || owner == null || owner <= 0) return;
    final pages = _chatPages..bind(session);
    final running = pages.restoring;
    if (running != null) return running;
    final task = _restorePrevious(owner, session);
    pages.restoring = task;
    try {
      await task;
    } finally {
      if (identical(pages.restoring, task)) pages.restoring = null;
    }
  }

  void resumeLoginHistory() {
    if (_chatPages.interrupted) unawaited(restoreLoginHistory());
  }

  Future<void> _restorePrevious(int owner, Object session) async {
    bool current() {
      if (_stopped ||
          owner != client.myProfileId ||
          !identical(session, client.callSession)) {
        return false;
      }
      _chatPages.interrupted = !client.canPrefetchHistory;
      return !_chatPages.interrupted;
    }

    try {
      await _serial;
      if (!current() || await storage.readMyUserId() != owner || !current()) {
        return;
      }
      // First make a missing LOGIN page visible. A normal LOGIN can show
      // recent chats immediately, while earlier pages are being fetched.
      if ((client.lastSyncedChats?.isEmpty ?? true) && canLoadMoreChats) {
        await loadMoreChats();
      }
      if (!current()) return;
      await Future.wait([
        _restoreChatList(current),
        _restoreRecentMessages(current),
      ]);
      if (_syncArchive && current()) await _restoreArchive(current);
    } catch (error) {
      if (!current()) return;
      _chatPages.retry = true;
      _log.i('Chat restore paused: ${error.runtimeType}');
    } finally {
      if (current()) _onChat.add(0);
    }
  }

  // Keep a verified continuous interval, never infer one from MIN/MAX in
  // messages: the old client might have cached only a handful of pushes.
  Future<void> _checkpoint(int id, bool Function() current) async {
    var range = _history[id]!;
    final rows = await db.raw.query(
      'history_ranges',
      where: 'chat_id=? AND server_id=?',
      whereArgs: [id, range.serverId],
    );
    if (!current()) return;
    if (rows.isNotEmpty) {
      final saved = rows.single;
      final first = saved['oldest'] as int;
      final last = saved['newest'] as int;
      // Keep the old anchor until the new pages actually reach it.
      if (range.oldest > last || range.newest < first) return;
      if (first < range.oldest) {
        range = (
          serverId: range.serverId,
          oldest: first,
          newest: range.newest,
          more: saved['more'] == 1,
        );
      } else if (first == range.oldest && saved['more'] == 0) {
        range = (
          serverId: range.serverId,
          oldest: first,
          newest: range.newest,
          more: false,
        );
      }
    }
    _history[id] = range;
    await db.raw.rawInsert(
      'INSERT OR REPLACE INTO history_ranges '
      '(chat_id,server_id,oldest,newest,more) VALUES (?,?,?,?,?)',
      [id, range.serverId, range.oldest, range.newest, range.more ? 1 : 0],
    );
  }

  // After the latest pages are visible, take turns between conversations.
  // Only fetch history metadata, never download the attachments themselves.
  Future<void> _restoreArchive(bool Function() current) async {
    final confirmed = {
      ..._chatPages.pageIds,
      for (final row in (client.lastSyncedChats ?? const []).whereType<Map>())
        if (!MessagesRepository._hidden(row) && row['id'] is int)
          row['id'] as int,
    };
    final chats = await db.chats();
    final pending = [
      for (final chat in chats)
        if (confirmed.contains(chat.serverChatId) &&
            !chat.isChannel &&
            chat.lastMessageTimeMs != null &&
            !historyFailed(chat.id))
          chat,
    ];
    var failures = 0;
    while (pending.isNotEmpty && current()) {
      final round = pending.toList();
      pending.clear();
      for (final chat in round) {
        if (!current()) return;
        final id = chat.id;
        if (_historyRevision.containsKey(id)) continue;
        if (_inFlightHistory.containsKey(id)) {
          await _inFlightHistory[id];
          if (!current() || _historyRevision.containsKey(id)) continue;
        }
        final before = _history[id];
        if (before != null && !before.more) continue;
        if (before == null) {
          await syncHistory(id);
        } else {
          await loadOlder(id);
        }
        if (!current()) return;
        final after = _history[id];
        failures = historyFailed(id) ? failures + 1 : 0;
        if (failures >= 2) return;
        if (failures == 0 &&
            after != null &&
            after.more &&
            after.serverId == chat.serverChatId &&
            after != before) {
          pending.add(chat);
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  Future<void> _restoreChatList(bool Function() current) async {
    // Bound unattended traffic even if a server returns an endless series
    // of different markers. Manual paging can always continue afterwards.
    for (var i = 0; i < 100 && current() && canLoadMoreChats; i++) {
      if (!await loadMoreChats()) break;
    }
  }

  Future<void> _restoreRecentMessages(bool Function() current) async {
    // Warm the LOGIN page sequentially. Only real history, never a
    // potentially shortened lastMessage preview, goes into the text cache.
    final snapshot = client.lastSyncedChats;
    final ids =
        snapshot == null || snapshot.isEmpty
            ? _chatPages.firstPageIds
            : {
              for (final row in snapshot.whereType<Map>())
                if (!MessagesRepository._hidden(row) && row['id'] is int)
                  row['id'] as int,
            };
    if (ids.isEmpty) return;
    final chats = await db.chats();
    var failures = 0;
    for (final chat in chats
        .where(
          (c) => ids.contains(c.serverChatId) && c.lastMessageTimeMs != null,
        )
        .take(_ChatPages.size)) {
      if (!current()) return;
      final id = chat.id;
      final recent = await db.raw.query(
        'messages',
        columns: ['time_ms'],
        where: 'chat_id = ? AND id IS NOT NULL',
        whereArgs: [id],
        orderBy: 'time_ms DESC',
        limit: 2,
      );
      if (!current()) return;
      if (_historyRevision.containsKey(id) ||
          _inFlightHistory.containsKey(id) ||
          (recent.isNotEmpty &&
              (recent.length > 1 || _history.containsKey(id)) &&
              (recent.first['time_ms'] as int) >= chat.lastMessageTimeMs!)) {
        continue;
      }
      await syncHistory(id);
      failures = historyFailed(id) ? failures + 1 : 0;
      if (failures >= 2) break;
    }
  }

  Future<bool> loadMoreChats() async {
    if (!canLoadMoreChats) return false;
    final owner = client.myProfileId!;
    final session = client.callSession!;
    final pages = _chatPages..bind(session);
    final active = pages.pending;
    if (active != null) return active;
    final request = _loadChatPage(owner, session, pages.marker!);
    pages.pending = request;
    try {
      final more = await request;
      if (identical(pages.pending, request)) pages.retry = false;
      return more;
    } finally {
      if (identical(pages.pending, request)) pages.pending = null;
    }
  }

  Future<bool> _loadChatPage(int owner, Object session, int marker) async {
    Future<void> checkOwner() async {
      if (await storage.readMyUserId() != owner ||
          _stopped ||
          owner != client.myProfileId ||
          !identical(session, client.callSession)) {
        throw const MaxNotConnected('Chat list session changed');
      }
    }

    await checkOwner();
    final page = await client.chatPage(marker: marker, count: _ChatPages.size);
    await checkOwner();
    final rows = page['chats'];
    final next = page['marker'];
    if (rows is! List ||
        rows.length > _ChatPages.size ||
        (next is! int && !(next == null && rows.length < _ChatPages.size)) ||
        page['error'] != null ||
        page['ok'] == false ||
        page['success'] == false) {
      throw const MaxError('Invalid chat list page');
    }

    // Page zero usually overlaps LOGIN. Never revive a local tombstone or
    // change a read counter from an older page. Saved messages are bound
    // separately by LOGIN. A conflicting duplicate is not a verified route.
    final fresh = <int, Map>{};
    final seen = <int>{};
    for (final row in rows.whereType<Map>()) {
      final id = row['id'];
      if (id is! int || id == 0) continue;
      if (!seen.add(id)) {
        fresh.remove(id);
        continue;
      }
      if (MessagesRepository._hidden(row) ||
          !const {
            'CHAT',
            'CHANNEL',
            'DIALOG',
          }.contains(row['type'] ?? row['chatType'])) {
        continue;
      }
      fresh[id] = row;
    }
    final activeIds = fresh.keys.toList();
    var repaired = false;
    if (fresh.isNotEmpty) {
      final ids = fresh.keys.toList();
      final known = await db.raw.query(
        'chats',
        columns: [
          'id',
          'server_chat_id',
          'peer_user_id',
          'is_group',
          'is_channel',
          'is_hidden',
          'last_message_time_ms',
        ],
        where: 'server_chat_id IN (${List.filled(ids.length, '?').join(',')})',
        whereArgs: ids,
      );
      for (final row in known) {
        final knownChat = MaxChat.fromDbRow(row);
        final item = fresh.remove(knownChat.serverChatId);
        if (knownChat.isHidden || item == null) continue;
        final last = item['lastMessage'];
        if (last is! Map ||
            MessagesRepository._hidden(last) ||
            (last.containsKey('chatId') &&
                maxWireInt(last['chatId']) != knownChat.serverChatId)) {
          continue;
        }
        final time = maxWireInt(last['time']);
        if (time == null ||
            time <= (knownChat.lastMessageTimeMs ?? 0) ||
            time >= 8640000000000000) {
          continue;
        }
        final type = item['type'] ?? item['chatType'];
        if (knownChat.isDialog) {
          final members = item['participants'];
          final sender = maxWireInt(last['sender']);
          if (type != 'DIALOG' ||
              members is! Map ||
              members.length != 2 ||
              (sender != owner && sender != knownChat.peerUserId)) {
            continue;
          }
          final ids = members.keys.map(maxWireInt).toSet();
          if (!ids.contains(owner) || !ids.contains(knownChat.peerUserId)) {
            continue;
          }
        } else if (!knownChat.isGroup ||
            type != (knownChat.isChannel ? 'CHANNEL' : 'CHAT')) {
          continue;
        }
        final preview = chatPreview(
          last['text'],
          last['attaches'] ?? last['attachments'],
        );
        if (preview.isEmpty) continue;
        await checkOwner();
        await db.updateChatPreview(
          chatId: knownChat.id,
          timeMs: time,
          preview: preview,
        );
        repaired = true;
      }
    }
    if (fresh.isNotEmpty) {
      await checkOwner();
      await _onSyncedChats(fresh.values.toList(), expectedSession: session);
      await checkOwner();
    }
    if (_stopped ||
        owner != client.myProfileId ||
        !identical(session, client.callSession)) {
      return false;
    }
    _chatPages.seen.add(marker);
    _chatPages.pageIds.addAll(activeIds);
    if (marker == 0) _chatPages.firstPageIds.addAll(activeIds);
    _chatPages.marker =
        next is int && !_chatPages.seen.contains(next) ? next : null;
    if (repaired) _onChat.add(0);
    return _chatPages.marker != null;
  }

  /// Find a contact's real server dialog without sending any messages.
  /// _onSyncedChats validates both participants and keeps the local row ID.
  /// Returns true only when a later explicit action may continue the search.
  Future<bool> findEarlierDialog(int localId, int peerId) async {
    if (peerId <= 0 || peerId == client.myProfileId || !canLoadMoreChats) {
      return false;
    }
    final session = client.callSession;
    // Bound the automatic search. A later refresh or scroll can continue it.
    for (var page = 0; page < 5; page++) {
      final matches = await db.dialogsForPeer(peerId, includeHidden: true);
      if (_stopped ||
          !identical(session, client.callSession) ||
          matches.length != 1 ||
          matches.single.id != localId ||
          matches.single.isHidden ||
          matches.single.isChannel ||
          matches.single.serverChatId != null) {
        return false;
      }
      if (!await loadMoreChats()) return false;
    }
    return true;
  }
}
