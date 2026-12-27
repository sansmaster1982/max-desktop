import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/constants.dart';
import '../max/models/attach.dart';
import '../max/models/chat.dart';
import '../max/models/contact.dart';
import '../max/models/message.dart';

typedef _AttachRow = Map<String, Object?>;

/// Локальная БД: чаты, сообщения, контакты, dedup id'шек.
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  /// Одна база на подтверждённый сервером профиль. Старая общая база
  /// в Documents не содержит надёжной привязки к аккаунту.
  static Future<AppDatabase> instance({required int accountId}) async {
    if (accountId <= 0) throw StateError('Нет подтверждённого профиля');
    final dir = await getApplicationSupportDirectory();
    final root = Directory(p.join(dir.path, 'Maxim', '$accountId'));
    await root.create(recursive: true);
    final path = p.join(root.path, AppMeta.dbName);
    return openAt(path);
  }

  static Future<AppDatabase> openAt(String path) async {
    final db = await openDatabase(
      path,
      version: 14,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
      onOpen: _recoverDownloads,
    );
    return AppDatabase._(db);
  }

  Future<void> close() => _db.close();

  // A new physical connection cannot have an in-flight HTTP transfer.
  // A legacy partial database may lack the attachment table altogether.
  static Future<void> _recoverDownloads(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(attachments)');
    if (!columns.any((row) => row['name'] == 'status')) return;
    await db.update(
      'attachments',
      {
        'status': MaxAttachStatus.idle.name,
        if (columns.any((row) => row['name'] == 'progress')) 'progress': 0.0,
      },
      where: 'status = ?',
      whereArgs: [MaxAttachStatus.downloading.name],
    );
  }

  static Future<void> _onUpgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    // КРИТИЧНО: старый форк max iso и master оба дошли до version 7, но с
    // РАЗНЫМИ схемами (max iso: messages.reactions/your_reaction, БЕЗ cid;
    // chats БЕЗ peer_user_id/server_chat_id. master — наоборот). Один номер
    // версии → sqflite не мигрирует, и записи master падают на отсутствующих
    // колонках (вставка сообщения/обновление чата молча кидают исключение —
    // отправка не работает, имена не строятся). На v8 пересоздаём БД по схеме
    // master. Данные не теряются по сути — чаты/история тянутся с сервера.
    if (oldVersion < 8) {
      final tables = await db.query(
        'sqlite_master',
        columns: ['name'],
        where:
            "type = 'table' AND name NOT LIKE 'sqlite_%' "
            "AND name NOT LIKE 'android_%'",
      );
      for (final t in tables) {
        await db.execute('DROP TABLE IF EXISTS ${t['name']}');
      }
      await _onCreate(db, newVersion);
      return;
    }
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE messages ADD COLUMN reply_to_id INTEGER');
      await db.execute('ALTER TABLE messages ADD COLUMN reply_to_preview TEXT');
    }
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE outbox (
          local_id TEXT PRIMARY KEY,
          chat_id INTEGER NOT NULL,
          text TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          attempts INTEGER NOT NULL DEFAULT 0
        )
      ''');
    }
    if (oldVersion < 4) {
      await _createAttachmentsTable(db);
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE messages ADD COLUMN edited_at INTEGER');
      await db.execute('ALTER TABLE attachments ADD COLUMN transcription TEXT');
    }
    if (oldVersion < 6) {
      await db.execute(
        'ALTER TABLE chats ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE chats ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE chats ADD COLUMN is_muted INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 7) {
      // Маршрутизация диалогов 1:1: peer_user_id = тип (диалог с userId),
      // server_chat_id = подтверждённый серверный chatId. cid = дедуп эхо.
      await db.execute('ALTER TABLE chats ADD COLUMN peer_user_id INTEGER');
      await db.execute('ALTER TABLE chats ADD COLUMN server_chat_id INTEGER');
      await db.execute('ALTER TABLE messages ADD COLUMN cid INTEGER');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_chats_server ON chats(server_chat_id)',
      );
    }
    if (oldVersion < 9) {
      // Кастомное имя контакта (локальный override): name_locked=1 → синк имён
      // (op32) больше не перетирает заданное пользователем имя чата.
      await db.execute(
        'ALTER TABLE chats ADD COLUMN name_locked INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 10) {
      await db.execute(
        'ALTER TABLE chats ADD COLUMN is_hidden INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 11) {
      await db.execute(
        'ALTER TABLE chats ADD COLUMN is_channel INTEGER NOT NULL DEFAULT 0',
      );
      await _createOutgoingCallsTable(db);
    }
    if (oldVersion < 12 &&
        (await db.rawQuery('PRAGMA table_info(messages)')).isNotEmpty) {
      // Old rows have no trusted indication of the send path.
      await db.execute('ALTER TABLE messages ADD COLUMN dm_binding TEXT');
    }
    if (oldVersion < 13 &&
        (await db.rawQuery('PRAGMA table_info(attachments)')).isNotEmpty) {
      await db.execute('ALTER TABLE attachments ADD COLUMN retry_digest TEXT');
      await db.execute('ALTER TABLE attachments ADD COLUMN upload_issue TEXT');
      await db.execute(
        'ALTER TABLE attachments ADD COLUMN http_status INTEGER',
      );
    }
    if (oldVersion < 14 &&
        (await db.rawQuery('PRAGMA table_info(chats)')).isNotEmpty) {
      await db.execute('ALTER TABLE chats ADD COLUMN local_unread_from INTEGER');
    }
  }

  static Future<void> _createOutgoingCallsTable(Database db) async {
    await db.execute('''
      CREATE TABLE outgoing_calls (
        peer_id INTEGER NOT NULL CHECK (peer_id > 0),
        started_ms INTEGER NOT NULL,
        video INTEGER NOT NULL CHECK (video IN (0, 1))
      )
    ''');
  }

  static Future<void> _createAttachmentsTable(Database db) async {
    await db.execute('''
      CREATE TABLE attachments (
        rowid_pk INTEGER PRIMARY KEY AUTOINCREMENT,
        message_local_id TEXT,
        message_server_id INTEGER,
        chat_id INTEGER NOT NULL,
        type TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'idle',
        token TEXT,
        file_id INTEGER,
        mime_type TEXT,
        size_bytes INTEGER,
        width INTEGER,
        height INTEGER,
        duration_ms INTEGER,
        local_path TEXT,
        download_url TEXT,
        thumbnail_url TEXT,
        file_name TEXT,
        progress REAL NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        transcription TEXT,
        retry_digest TEXT,
        upload_issue TEXT,
        http_status INTEGER
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_att_local ON attachments(message_local_id)
    ''');
    await db.execute('''
      CREATE INDEX idx_att_server ON attachments(message_server_id)
    ''');
    await db.execute('''
      CREATE INDEX idx_att_chat ON attachments(chat_id)
    ''');
  }

  static Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE chats (
        id INTEGER PRIMARY KEY,
        title TEXT,
        avatar_url TEXT,
        is_group INTEGER NOT NULL DEFAULT 0,
        is_channel INTEGER NOT NULL DEFAULT 0,
        last_message_time_ms INTEGER,
        last_message_preview TEXT,
        unread_count INTEGER NOT NULL DEFAULT 0,
        local_unread_from INTEGER,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        is_archived INTEGER NOT NULL DEFAULT 0,
        is_hidden INTEGER NOT NULL DEFAULT 0,
        is_muted INTEGER NOT NULL DEFAULT 0,
        peer_user_id INTEGER,
        server_chat_id INTEGER,
        name_locked INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_chats_time ON chats(last_message_time_ms DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_chats_server ON chats(server_chat_id)
    ''');

    await db.execute('''
      CREATE TABLE messages (
        rowid_pk INTEGER PRIMARY KEY AUTOINCREMENT,
        id INTEGER,
        local_id TEXT,
        chat_id INTEGER NOT NULL,
        sender_id INTEGER,
        text TEXT NOT NULL,
        time_ms INTEGER NOT NULL,
        direction TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'sent',
        reply_to_id INTEGER,
        reply_to_preview TEXT,
        dm_binding TEXT,
        edited_at INTEGER,
        cid INTEGER
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_messages_chat_time
        ON messages(chat_id, time_ms DESC)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_messages_id
        ON messages(id) WHERE id IS NOT NULL
    ''');

    await db.execute('''
      CREATE TABLE contacts (
        id INTEGER PRIMARY KEY,
        name TEXT,
        phone TEXT,
        avatar_url TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE processed_message_ids (
        id INTEGER PRIMARY KEY,
        seen_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE outbox (
        local_id TEXT PRIMARY KEY,
        chat_id INTEGER NOT NULL,
        text TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await _createAttachmentsTable(db);
    await _createOutgoingCallsTable(db);
  }

  Database get raw => _db;

  // ───────────────────────── chats ─────────────────────────

  Future<List<MaxChat>> chats({bool includeArchived = false}) async {
    // Превью может ещё не быть у сообщения из истории или очереди.
    // Проверяем содержимое только у кандидатов, в том же снимке SQLite.
    final rows = await _db.rawQuery(
      '''
      SELECT c.*, CASE WHEN c.peer_user_id > 0 AND c.server_chat_id IS NOT 0
        AND c.is_group = 0 AND c.is_channel = 0 AND c.is_pinned = 0
        AND c.is_muted = 0 AND c.name_locked = 0 AND c.unread_count = 0
        AND c.last_message_time_ms IS NULL
        AND COALESCE(TRIM(c.last_message_preview), '') = ''
      THEN NOT EXISTS (SELECT 1 FROM messages WHERE chat_id = c.id)
        AND NOT EXISTS (SELECT 1 FROM attachments WHERE chat_id = c.id)
        AND NOT EXISTS (SELECT 1 FROM outbox WHERE chat_id = c.id)
      ELSE 0 END AS empty_dialog
      FROM chats c WHERE c.is_hidden = 0 AND (c.is_archived = 0 OR ?)
      ORDER BY c.is_pinned DESC, c.last_message_time_ms DESC
    ''',
      [includeArchived ? 1 : 0],
    );
    return rows.map(MaxChat.fromDbRow).toList();
  }

  Future<List<MaxChat>> archivedChats() async {
    final rows = await _db.query(
      'chats',
      where: 'is_archived = 1 AND is_hidden = 0',
      orderBy: 'last_message_time_ms DESC',
    );
    return rows.map(MaxChat.fromDbRow).toList();
  }

  Future<void> setChatFlag(
    int id, {
    bool? pinned,
    bool? archived,
    bool? muted,
  }) async {
    final values = <String, Object?>{};
    if (pinned != null) values['is_pinned'] = pinned ? 1 : 0;
    if (archived != null) values['is_archived'] = archived ? 1 : 0;
    if (muted != null) values['is_muted'] = muted ? 1 : 0;
    if (values.isEmpty) return;
    await _db.update('chats', values, where: 'id = ?', whereArgs: [id]);
  }

  Future<MaxChat?> chat(int id) async {
    final rows = await _db.query(
      'chats',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MaxChat.fromDbRow(rows.first);
  }

  Future<({int visible, int hidden})> chatCounts() async {
    final totals =
        (await _db.rawQuery(
          'SELECT COUNT(*) AS total, COALESCE(SUM(is_hidden),0) AS hidden FROM chats',
        )).single;
    final hidden = totals['hidden'] as int;
    return (visible: (totals['total'] as int) - hidden, hidden: hidden);
  }

  Future<List<MaxChat>> dialogsForPeer(
    int peerId, {
    bool includeHidden = false,
  }) async {
    final rows = await _db.query(
      'chats',
      where: 'peer_user_id = ? AND is_group = 0 AND (is_hidden = 0 OR ?)',
      whereArgs: [peerId, includeHidden ? 1 : 0],
    );
    return rows.map(MaxChat.fromDbRow).toList();
  }

  Future<int> freeLocalId(int preferred) async {
    if (await chat(preferred) == null) return preferred;
    var id = -0x4000000000000000;
    while (await chat(id) != null) {
      id++;
    }
    return id;
  }

  Future<void> hideServerChat(int id) async {
    final count = await _db.update(
      'chats',
      {'is_hidden': 1, 'unread_count': 0, 'local_unread_from': null},
      where:
          'server_chat_id = ? OR (id = ? AND server_chat_id IS NULL AND peer_user_id IS NULL)',
      whereArgs: [id, id],
    );
    if (count == 0) {
      // Remember the server's decision even when a delayed push arrives first
      // on the next login. No title or message data is needed for this row.
      final localId = await freeLocalId(id);
      await _db.insert(
        'chats',
        MaxChat(id: localId, serverChatId: id, isHidden: true).toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  Future<void> upsertChat(MaxChat c) async {
    // LOGIN can report zero even when the user has set a local reminder.
    // Preserve it in the same statement, without an extra read per chat.
    final data = c.toMap()..remove('unread_count');
    final params = List.filled(data.length, '?').join(', ');
    await _db.rawInsert(
      '''
      INSERT OR REPLACE INTO chats (${data.keys.join(', ')}, unread_count, local_unread_from)
      SELECT $params, MAX(?, COALESCE(old.unread_count, 0)), old.local_unread_from
      FROM (SELECT ? AS id) incoming
      LEFT JOIN chats old ON old.id = incoming.id AND ? = 0
        AND old.local_unread_from IS NOT NULL AND EXISTS (
          SELECT 1 FROM messages WHERE chat_id = old.id AND id = old.local_unread_from
        )
    ''',
      [...data.values, c.unreadCount, c.id, c.isHidden ? 1 : 0],
    );
  }

  /// Проставить подтверждённый серверный chatId диалогу (после op 64).
  /// id строки НЕ меняется — UI/провайдеры остаются на месте.
  Future<void> setServerChatId(int localChatId, int serverChatId) async {
    await _db.update(
      'chats',
      {'server_chat_id': serverChatId},
      where: 'id = ?',
      whereArgs: [localChatId],
    );
  }

  /// ACK первого сообщения может прийти после его копии в push.
  /// Сохраняем локальный id и peer диалога, к которому привязан Dark Message.
  Future<void> confirmDialogRoute({
    required int localId,
    required int serverId,
    required int peer,
    required int owner,
    required int? messageId,
    required int? cid,
  }) async {
    if (serverId == 0 || peer <= 0 || peer == owner || owner <= 0) return;
    await _db.transaction((txn) async {
      final local = await txn.rawQuery(
        '''
        SELECT id FROM chats WHERE id = ? AND peer_user_id = ?
          AND server_chat_id IS NULL AND is_hidden = 0
          AND is_group = 0 AND is_channel = 0
      ''',
        [localId, peer],
      );
      if (local.isEmpty) return;
      final routes = await txn.query(
        'chats',
        where: 'server_chat_id = ?',
        whereArgs: [serverId],
        limit: 2,
      );
      if (routes.isNotEmpty) {
        if (routes.length != 1 || messageId == null || messageId == 0) return;
        // Только нетронутая заглушка updateChatPreview с одним исходящим
        // текстом. Другой маршрут, история, медиа или настройки неприкосновенны.
        final stub = MaxChat.fromDbRow(routes.single);
        if (stub.id != serverId ||
            stub.title != 'Чат $serverId' ||
            stub.isDialog ||
            stub.isGroup ||
            stub.isChannel ||
            stub.isHidden ||
            stub.isPinned ||
            stub.isArchived ||
            stub.isMuted ||
            stub.nameLocked ||
            stub.avatarUrl != null ||
            stub.unreadCount != 0) {
          return;
        }
        final matches = await txn.rawQuery(
          '''
          SELECT p.rowid_pk, p.cid, p.status FROM messages p
          JOIN messages e ON e.text = p.text AND e.sender_id = p.sender_id
          WHERE p.chat_id = ? AND p.id IS NULL AND p.local_id IS NOT NULL
            AND p.direction = 'outgoing' AND p.sender_id = ?
            AND e.chat_id = ? AND e.id = ? AND e.local_id IS NULL
            AND e.direction = 'outgoing' AND e.status = 'sent'
            AND e.edited_at IS NULL AND e.reply_to_id IS NULL
            AND e.text <> '' AND e.text = ? AND e.time_ms = ?
            AND NOT EXISTS (SELECT 1 FROM messages WHERE chat_id = e.chat_id
                            AND rowid_pk <> e.rowid_pk)
            AND NOT EXISTS (SELECT 1 FROM outbox WHERE chat_id = e.chat_id)
            AND NOT EXISTS (SELECT 1 FROM attachments WHERE chat_id = e.chat_id
                            OR message_local_id = p.local_id)
          LIMIT 2
        ''',
          [
            localId,
            owner,
            serverId,
            messageId,
            stub.lastMessagePreview,
            stub.lastMessageTimeMs,
          ],
        );
        if (matches.length != 1 ||
            matches.single['status'] != MessageStatus.pending.name ||
            matches.single['cid'] == null ||
            (cid != null && matches.single['cid'] != cid)) {
          return;
        }
        await txn.delete('messages', where: 'id = ?', whereArgs: [messageId]);
        await txn.update(
          'messages',
          {'id': messageId, 'status': MessageStatus.sent.name},
          where: 'rowid_pk = ?',
          whereArgs: [matches.single['rowid_pk']],
        );
        await txn.delete('chats', where: 'id = ?', whereArgs: [stub.id]);
      }
      await txn.update(
        'chats',
        {'server_chat_id': serverId},
        where: 'id = ?',
        whereArgs: [localId],
      );
    });
  }

  Future<void> deleteChat(int id) async {
    await _db.delete('chats', where: 'id = ?', whereArgs: [id]);
  }

  /// Перенести сообщения из одного локального чата в другой — для дедупа
  /// диалога (синк-строка по серверному chatId сливается со строкой, открытой
  /// из контакта по peerUserId).
  Future<void> reassignMessages(int fromChatId, int toChatId) async {
    await _db.update(
      'messages',
      {'chat_id': toChatId},
      where: 'chat_id = ?',
      whereArgs: [fromChatId],
    );
  }

  /// Локальное переименование собеседника: задаёт title и ставит name_locked=1,
  /// чтобы синк имён (op32) больше не перетирал заданное пользователем имя.
  Future<void> setChatLocalName(int id, String title) async {
    await _db.update(
      'chats',
      {'title': title, 'name_locked': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Локальная строка чата по подтверждённому серверному chatId.
  Future<MaxChat?> chatByServerId(int serverChatId) async {
    final rows = await _db.query(
      'chats',
      where: 'server_chat_id = ?',
      whereArgs: [serverChatId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MaxChat.fromDbRow(rows.first);
  }

  /// Локальный chatId, под которым лежит чат с данным серверным id.
  /// Если отдельной строки-диалога нет — возвращает сам serverChatId
  /// (обычные чаты/группы писались под своим серверным id).
  Future<int> localChatIdForServer(int serverChatId) async {
    final c = await chatByServerId(serverChatId);
    if (c != null) return c.id;
    final row = await chat(serverChatId);
    if (row == null || (row.peerUserId == null && row.serverChatId == null)) {
      return serverChatId;
    }
    final id = await freeLocalId(serverChatId);
    await upsertChat(MaxChat(id: id, serverChatId: serverChatId));
    return id;
  }

  Future<void> updateChatPreview({
    required int chatId,
    required int timeMs,
    required String preview,
    int incUnread = 0,
    int? peerUserId,
  }) async {
    final existing = await chat(chatId);
    if (existing == null) {
      await upsertChat(
        MaxChat(
          id: chatId,
          title: 'Чат $chatId',
          serverChatId: peerUserId == null ? chatId : null,
          lastMessageTimeMs: timeMs,
          lastMessagePreview: preview,
          unreadCount: incUnread,
          peerUserId: peerUserId,
        ),
      );
    } else {
      if (existing.isHidden || timeMs < (existing.lastMessageTimeMs ?? 0)) {
        return;
      }
      await _db.rawUpdate(
        'UPDATE chats SET last_message_time_ms=?, last_message_preview=?, unread_count=unread_count+? '
        'WHERE id=? AND is_hidden=0 AND (last_message_time_ms IS NULL OR last_message_time_ms<=?)',
        [timeMs, preview, incUnread, chatId, timeMs],
      );
    }
  }

  /// Same order as messages(), including messages sent in one millisecond.
  /// Count incoming rows only, with one reminder for an outgoing tail.
  Future<bool> markUnread(int chatId, int messageId) async {
    if (messageId == 0) return false;
    final updated = await _db.rawUpdate(
      '''
      UPDATE chats SET local_unread_from = ?, unread_count = MAX(unread_count, 1, (
        SELECT COUNT(*) FROM messages anchor JOIN messages m
          ON m.chat_id = anchor.chat_id AND m.time_ms >= anchor.time_ms
        WHERE anchor.id = ? AND anchor.chat_id = chats.id
          AND (m.time_ms > anchor.time_ms OR m.rowid >= anchor.rowid)
          AND m.direction = 'incoming'
      ))
      WHERE id = ? AND is_hidden = 0
        AND EXISTS (SELECT 1 FROM messages WHERE chat_id = chats.id AND id = ?)
    ''',
      [messageId, messageId, chatId, messageId],
    );
    return updated == 1;
  }

  Future<void> resetUnread(int chatId) async {
    await _db.update(
      'chats',
      {'unread_count': 0, 'local_unread_from': null},
      where: 'id = ?',
      whereArgs: [chatId],
    );
  }

  // ──────────────────────── messages ───────────────────────

  Future<List<MaxMessage>> messages(int chatId, {int limit = 200}) async {
    final rows = await _db.query(
      'messages',
      where: 'chat_id = ?',
      whereArgs: [chatId],
      orderBy: 'time_ms DESC, rowid DESC',
      limit: limit,
    );
    if (rows.isEmpty) return const [];
    final base = rows.reversed.map(MaxMessage.fromDbRow).toList();
    // A confirmed upload has both keys. Resolve each attachment row once,
    // retaining order even when a later sync only knows the server id.
    final local = {
      for (final m in base)
        if (m.localId != null) m.localId!: m,
    };
    final server = {
      for (final m in base)
        if (m.id != null) m.id!: m,
    };
    final attachments = Map<MaxMessage, List<MaxAttach>>.identity();
    final attRows = await _historyAttachments(chatId, base);
    for (final r in _visibleAttachments(attRows)) {
      final lid = r['message_local_id'] as String?;
      final sid = (r['message_server_id'] as num?)?.toInt();
      final owner = local[lid] ?? server[sid];
      if (owner == null) continue;
      attachments.putIfAbsent(owner, () => []).add(MaxAttach.fromDbRow(r));
    }
    return [
      for (final m in base) m.copyWith(attaches: attachments[m] ?? const []),
    ];
  }

  Future<List<_AttachRow>> _historyAttachments(
    int chatId,
    List<MaxMessage> messages,
  ) async {
    // At most two keys per message plus chat_id, below SQLite's 999 binds.
    const chunkSize = 450;
    final byRow = <int, _AttachRow>{};
    for (var start = 0; start < messages.length; start += chunkSize) {
      final chunk = messages.skip(start).take(chunkSize);
      final local = chunk.map((m) => m.localId).whereType<String>().toList();
      final server = chunk.map((m) => m.id).whereType<int>().toList();
      final lookups = [
        if (local.isNotEmpty)
          'SELECT rowid_pk FROM attachments WHERE message_local_id IN '
              '(${List.filled(local.length, '?').join(',')})',
        if (server.isNotEmpty)
          'SELECT rowid_pk FROM attachments WHERE message_server_id IN '
              '(${List.filled(server.length, '?').join(',')})',
      ];
      if (lookups.isEmpty) continue;
      // Separate key lookups let SQLite use both attachment indexes instead
      // of scanning the chat. IN yields one row even if both keys match.
      final rows = await _db.query(
        'attachments',
        where: 'chat_id = ? AND rowid_pk IN (${lookups.join(' UNION ALL ')})',
        whereArgs: [chatId, ...local, ...server],
        orderBy: 'rowid_pk ASC',
      );
      if (messages.length <= chunkSize) return rows;
      for (final row in rows) {
        byRow[row['rowid_pk'] as int] = row;
      }
    }
    // Restore global insertion order before folding legacy duplicates.
    final ids = byRow.keys.toList()..sort();
    return [for (final id in ids) byRow[id]!];
  }

  Future<int> insertMessage(
    MaxMessage m, {
    int? cid,
    String? darkBinding,
  }) async {
    return _db.insert('messages', {
      ...m.toMap(),
      if (cid != null) 'cid': cid,
      if (darkBinding != null) 'dm_binding': darkBinding,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// id самого старого сообщения в чате с серверным id (для пагинации).
  /// Возвращает null если в чате нет сообщений с проставленным id.
  Future<int?> oldestServerMessageId(int chatId) async {
    final rows = await _db.query(
      'messages',
      columns: ['id'],
      where: 'chat_id = ? AND id IS NOT NULL',
      whereArgs: [chatId],
      orderBy: 'time_ms ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['id'] as int?;
  }

  /// Сообщение по серверному id (для построения reply-превью).
  Future<MaxMessage?> messageById(int id) async {
    final rows = await _db.query(
      'messages',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MaxMessage.fromDbRow(rows.first);
  }

  /// Подтверждение и удаление из очереди должны пережить перезапуск вместе.
  /// Один cid без подтверждённых автора и диалога неоднозначен.
  Future<bool> linkEchoByCid({
    required int chatId,
    required int owner,
    required int cid,
    required int serverId,
  }) async {
    if (owner <= 0 || cid == 0 || serverId == 0) return false;
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'messages',
        columns: ['rowid_pk', 'local_id', 'id'],
        where:
            'chat_id = ? AND sender_id = ? AND direction = ? '
            'AND cid = ? AND local_id IS NOT NULL',
        whereArgs: [chatId, owner, MessageDirection.outgoing.name, cid],
        limit: 2,
      );
      if (rows.length != 1) return false;
      final row = rows.single;
      if (row['id'] != null && row['id'] != serverId) return false;
      if (row['id'] == null) {
        final updated = await txn.update(
          'messages',
          {'id': serverId, 'status': MessageStatus.sent.name},
          where: 'rowid_pk = ?',
          whereArgs: [row['rowid_pk']],
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (updated != 1) return false;
      }
      await txn.delete(
        'outbox',
        where: 'local_id = ? AND chat_id = ?',
        whereArgs: [row['local_id'], chatId],
      );
      await txn.update(
        'attachments',
        {'message_server_id': serverId},
        where:
            'message_local_id = ? AND chat_id = ? AND message_server_id IS NULL',
        whereArgs: [row['local_id'], chatId],
      );
      return true;
    });
  }

  Future<void> updateMessageByLocalId(
    String localId, {
    int? serverId,
    MessageStatus? status,
    int? cid,
  }) async {
    final values = <String, Object?>{};
    if (serverId != null) values['id'] = serverId;
    if (status != null) values['status'] = status.name;
    if (cid != null) values['cid'] = cid;
    if (values.isEmpty) return;
    await _db.update(
      'messages',
      values,
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  /// Применить редактирование (opcode 67) локально: меняем текст и время правки.
  Future<void> updateMessageEdit(
    int serverId,
    String newText,
    int editedAtMs,
  ) async {
    await _db.update(
      'messages',
      {'text': newText, 'edited_at': editedAtMs},
      where: 'id = ?',
      whereArgs: [serverId],
    );
  }

  // ──────────────────────── contacts ───────────────────────

  Future<List<MaxContact>> contacts() async {
    final rows = await _db.query('contacts', orderBy: 'name COLLATE NOCASE');
    return rows.map(MaxContact.fromDbRow).toList();
  }

  Future<MaxContact?> contact(int id) async {
    final rows = await _db.query(
      'contacts',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MaxContact.fromDbRow(rows.first);
  }

  Future<void> upsertContact(MaxContact c, {bool clearAvatar = false}) async {
    // Partial profiles do not include every field. REPLACE would silently
    // erase the omitted values, including the locally cached portrait.
    final values =
        c.toMap()..removeWhere((_, value) => value == null || value == '');
    await _db.transaction((txn) async {
      final changed = await txn.update(
        'contacts',
        values,
        where: 'id = ?',
        whereArgs: [c.id],
      );
      if (changed == 0) await txn.insert('contacts', values);
      if (clearAvatar) await _clearContactAvatar(txn, c.id);
    });
  }

  Future<void> clearContactAvatar(int peerId) =>
      _db.transaction((txn) => _clearContactAvatar(txn, peerId));

  Future<void> _clearContactAvatar(DatabaseExecutor txn, int peerId) async {
    const empty = {'avatar_url': null};
    await txn.update('contacts', empty, where: 'id=?', whereArgs: [peerId]);
    await txn.update(
      'chats',
      empty,
      where: 'peer_user_id=? AND is_group=0 AND is_channel=0',
      whereArgs: [peerId],
    );
  }

  Future<void> deleteContact(int id) async {
    await _db.delete('contacts', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<MaxContact>> searchContacts(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      return contacts();
    }
    final like = '%${q.toLowerCase()}%';
    final rows = await _db.query(
      'contacts',
      where: 'LOWER(name) LIKE ? OR LOWER(phone) LIKE ?',
      whereArgs: [like, like],
      orderBy: 'name COLLATE NOCASE',
    );
    return rows.map(MaxContact.fromDbRow).toList();
  }

  // ─────────────────────── processed ids ───────────────────

  Future<bool> isProcessed(int messageId) async {
    final r = await _db.query(
      'processed_message_ids',
      where: 'id = ?',
      whereArgs: [messageId],
      limit: 1,
    );
    return r.isNotEmpty;
  }

  Future<void> markProcessed(int messageId) async {
    await _db.insert('processed_message_ids', {
      'id': messageId,
      'seen_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  // ──────────────────────── outbox ─────────────────────────

  /// Keep the files, cid and local message even if no reconnect occurs
  /// between enabling and disabling Dark Message. A late echo can still win.
  Future<Set<int>> holdUnprotected({
    required int owner,
    required int chatId,
    required String binding,
    int? peer,
    String? localId,
  }) => _db.transaction((txn) async {
    final ids = <int>{chatId};
    if (peer != null) {
      final aliases = await txn.query(
        'chats',
        columns: ['id'],
        where: 'peer_user_id=? AND is_group=0 AND is_channel=0',
        whereArgs: [peer],
      );
      ids.addAll(aliases.map((row) => row['id'] as int));
    }
    final changed = <int>{};
    for (final id in ids) {
      final count = await txn.update(
        'messages',
        {'status': MessageStatus.held.name},
        where: '''
          chat_id=? AND sender_id=? AND id IS NULL AND local_id IS NOT NULL
          AND direction=? AND status IN (?,?)
          AND (dm_binding IS NULL OR dm_binding<>? OR reply_to_id IS NOT NULL)
          ${localId == null ? '' : 'AND local_id=?'}
        ''',
        whereArgs: [
          id,
          owner,
          MessageDirection.outgoing.name,
          MessageStatus.pending.name,
          MessageStatus.failed.name,
          binding,
          if (localId != null) localId,
        ],
      );
      if (count == 0) continue;
      await txn.delete(
        'outbox',
        where: '''
          chat_id=? AND local_id IN (
            SELECT local_id FROM messages
            WHERE chat_id=? AND sender_id=? AND status=? AND id IS NULL
          )
        ''',
        whereArgs: [id, id, owner, MessageStatus.held.name],
      );
      changed.add(id);
    }
    return changed;
  });

  /// A single explicit retry cannot requeue another bubble. The expected
  /// status prevents an old "retry failed" tap from releasing a new hold.
  Future<bool> retryUnconfirmed({
    required int owner,
    required int chatId,
    required String localId,
    required String binding,
    required bool confirmHeld,
  }) => _db.transaction((txn) async {
    final rows = await txn.query(
      'messages',
      columns: ['rowid_pk', 'text'],
      where: '''
        local_id=? AND chat_id=? AND sender_id=? AND id IS NULL
        AND direction=? AND status=? AND (dm_binding IS NULL OR dm_binding=?)
      ''',
      whereArgs: [
        localId,
        chatId,
        owner,
        MessageDirection.outgoing.name,
        (confirmHeld ? MessageStatus.held : MessageStatus.failed).name,
        binding,
      ],
      limit: 2,
    );
    if (rows.length != 1) return false;
    // Only requeue files whose original bytes can be verified. Rows from
    // older builds lack a fingerprint and must be selected again.
    await txn.update(
      'attachments',
      {'status': MaxAttachStatus.waiting.name},
      where:
          'message_local_id=? AND chat_id=? AND message_server_id IS NULL '
          'AND status=? AND retry_digest IS NOT NULL',
      whereArgs: [localId, chatId, MaxAttachStatus.failed.name],
    );
    await txn.insert('outbox', {
      'local_id': localId,
      'chat_id': chatId,
      'text': rows.single['text'],
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    await txn.update(
      'messages',
      {'status': MessageStatus.pending.name},
      where: 'rowid_pk=?',
      whereArgs: [rows.single['rowid_pk']],
    );
    return true;
  });

  /// Запомнить прерванные загрузки и состояние сообщения одной транзакцией.
  Future<void> interruptUpload({
    required String localId,
    required int chatId,
    required Map<int, String?> remaining,
    required UploadIssue issue,
    required int? httpStatus,
    required bool queue,
  }) => _db.transaction((txn) async {
    final failedRow = remaining.keys.first;
    for (final entry in remaining.entries) {
      await txn.update(
        'attachments',
        {
          'status':
              (queue ? MaxAttachStatus.waiting : MaxAttachStatus.failed).name,
          'retry_digest': entry.value,
          'upload_issue': entry.key == failedRow ? issue.name : null,
          'http_status': entry.key == failedRow ? httpStatus : null,
        },
        where:
            'rowid_pk=? AND message_local_id=? AND chat_id=? AND message_server_id IS NULL AND status=?',
        whereArgs: [entry.key, localId, chatId, MaxAttachStatus.uploading.name],
      );
    }
    if (queue) {
      await txn.rawInsert(
        '''
        INSERT OR IGNORE INTO outbox (local_id, chat_id, text, created_at)
        SELECT local_id, chat_id, text, ? FROM messages
        WHERE local_id=? AND chat_id=? AND id IS NULL AND direction=? AND status=?
      ''',
        [
          DateTime.now().millisecondsSinceEpoch,
          localId,
          chatId,
          MessageDirection.outgoing.name,
          MessageStatus.pending.name,
        ],
      );
    } else {
      await txn.update(
        'messages',
        {'status': MessageStatus.failed.name},
        where:
            'local_id=? AND chat_id=? AND id IS NULL AND direction=? AND status=?',
        whereArgs: [
          localId,
          chatId,
          MessageDirection.outgoing.name,
          MessageStatus.pending.name,
        ],
      );
    }
  });

  Future<void> enqueueOutbox({
    required String localId,
    required int chatId,
    required String text,
  }) async {
    // Эхо могло прийти раньше таймаута исходного запроса.
    await _db.rawInsert(
      '''
      INSERT OR IGNORE INTO outbox (local_id, chat_id, text, created_at)
      SELECT local_id, chat_id, text, ? FROM messages
      WHERE local_id = ? AND chat_id = ? AND text = ? AND id IS NULL
        AND direction = ? AND status = ?
    ''',
      [
        DateTime.now().millisecondsSinceEpoch,
        localId,
        chatId,
        text,
        MessageDirection.outgoing.name,
        MessageStatus.pending.name,
      ],
    );
  }

  /// Снимок очереди устаревает, пока загружаются вложения и маршрут.
  /// Перед записью в сокет повторно проверяем, что повтор ещё нужен.
  Future<int?> pendingOutboxCid(String localId, int chatId, int owner) {
    return _db.transaction((txn) async {
      final rows = await txn.rawQuery(
        '''
        SELECT m.rowid_pk, m.cid FROM outbox o
        JOIN messages m ON m.local_id = o.local_id AND m.chat_id = o.chat_id
        WHERE o.local_id = ? AND o.chat_id = ? AND m.sender_id = ?
          AND m.direction = ? AND m.status = ? AND m.id IS NULL AND m.text = o.text
        LIMIT 2
      ''',
        [
          localId,
          chatId,
          owner,
          MessageDirection.outgoing.name,
          MessageStatus.pending.name,
        ],
      );
      if (rows.length != 1) return null;
      final row = rows.single;
      final saved = row['cid'] as int?;
      if (saved != null) return saved;
      // Старые версии не сохраняли cid для медиа перед отправкой.
      final cid = DateTime.now().microsecondsSinceEpoch;
      await txn.update(
        'messages',
        {'cid': cid},
        where: 'rowid_pk = ?',
        whereArgs: [row['rowid_pk']],
      );
      return cid;
    });
  }

  /// Все pending-записи в очереди отправки, в порядке появления.
  Future<List<Map<String, Object?>>> dequeueOutbox() async {
    return _db.query('outbox', orderBy: 'created_at ASC');
  }

  Future<void> removeOutbox(String localId) async {
    await _db.delete('outbox', where: 'local_id = ?', whereArgs: [localId]);
  }

  /// An echo or a policy hold arriving during upload wins over a late error.
  Future<void> failOutbox(
    String localId,
    int chatId,
    MessageStatus status,
  ) => _db.transaction((txn) async {
    final changed = await txn.update(
      'messages',
      {'status': status.name},
      where:
          'local_id=? AND chat_id=? AND id IS NULL AND direction=? AND status=?',
      whereArgs: [
        localId,
        chatId,
        MessageDirection.outgoing.name,
        MessageStatus.pending.name,
      ],
    );
    if (changed == 0) return;
    await txn.update(
      'attachments',
      {'status': MaxAttachStatus.failed.name},
      where:
          'message_local_id=? AND chat_id=? AND message_server_id IS NULL AND status=?',
      whereArgs: [localId, chatId, MaxAttachStatus.waiting.name],
    );
    await txn.delete(
      'outbox',
      where: 'local_id=? AND chat_id=?',
      whereArgs: [localId, chatId],
    );
  });

  Future<void> incOutboxAttempts(String localId) async {
    await _db.rawUpdate(
      'UPDATE outbox SET attempts = attempts + 1 WHERE local_id = ?',
      [localId],
    );
  }

  /// Сообщения определённого чата со статусом [status]. Используется
  /// для ручного retry «не отправленных» из UI.
  Future<List<MaxMessage>> messagesByStatus(
    int chatId,
    MessageStatus status,
  ) async {
    final rows = await _db.query(
      'messages',
      where: 'chat_id = ? AND status = ?',
      whereArgs: [chatId, status.name],
      orderBy: 'time_ms ASC',
    );
    return rows.map(MaxMessage.fromDbRow).toList();
  }

  Future<void> wipe() async {
    await _db.delete('outgoing_calls');
    await _db.delete('messages');
    await _db.delete('chats');
    await _db.delete('contacts');
    await _db.delete('processed_message_ids');
    await _db.delete('outbox');
    await _db.delete('attachments');
  }

  // ─────────────────────── attachments ─────────────────────

  // Only server-supplied fields can change on a history refresh. Preserve the
  // row identity, download state, transcription, local path and retry data.
  static _AttachRow _fileMetadata(_AttachRow old, _AttachRow fresh) {
    bool protected(Object? name) =>
        name is String && name.trimRight().toLowerCase().endsWith('.darkm');
    final fields = <String, Object?>{};
    for (final key in const [
      'file_name',
      'mime_type',
      'size_bytes',
      'token',
      'download_url',
      'thumbnail_url',
      'width',
      'height',
      'duration_ms',
    ]) {
      final value = fresh[key];
      if (value == null || value is String && value.trim().isEmpty) continue;
      if (key == 'file_name' && protected(old[key]) && !protected(value)) {
        continue;
      }
      fields[key] = value;
    }
    return fields;
  }

  static const _identifiedTypes = {'FILE', 'PHOTO', 'VIDEO', 'VIDEO_MSG'};

  // Older clients appended the same server attachment on every sync. Fold only
  // confirmed identities when reading. Never drop a queue row or alter the
  // underlying data. The same file sent in another message is independent.
  static List<_AttachRow> _visibleAttachments(List<_AttachRow> rows) {
    final result = <_AttachRow>[];
    final seen = <(int, int, String, int), int>{};
    for (final row in rows) {
      final chat = row['chat_id'];
      final message = row['message_server_id'];
      final id = row['file_id'];
      final type = row['type'];
      if (type is! String ||
          !_identifiedTypes.contains(type) ||
          chat is! int ||
          message is! int ||
          message == 0 ||
          id is! int ||
          id == 0) {
        result.add(row);
        continue;
      }
      final key = (chat, message, type, id);
      final index = seen[key];
      if (index == null) {
        seen[key] = result.length;
        result.add(row);
        continue;
      }
      final previous = result[index];
      if (previous['message_local_id'] != null) {
        if (row['message_local_id'] != null) result.add(row);
        continue;
      }
      if (row['message_local_id'] != null) {
        result[index] = row;
        continue;
      }
      final (old, fresh) =
          (row['rowid_pk'] as int) > (previous['rowid_pk'] as int)
              ? (previous, row)
              : (row, previous);
      final cached =
          fresh['local_path'] != null ||
                  old['local_path'] == null && fresh['status'] == 'downloading'
              ? fresh
              : old;
      result[index] = {
        ...cached,
        ..._fileMetadata(const {}, old),
        ..._fileMetadata(old, fresh),
        'transcription': fresh['transcription'] ?? old['transcription'],
      };
    }
    return result;
  }

  Future<int> insertAttach(
    MaxAttach a, {
    String? messageLocalId,
    int? messageServerId,
    int? messageSenderId,
    required int chatId,
  }) async {
    final fields =
        a.toDbMap()
          ..['message_local_id'] = messageLocalId
          ..['message_server_id'] = messageServerId
          ..['chat_id'] = chatId
          ..['created_at'] = DateTime.now().millisecondsSinceEpoch;
    if (messageLocalId != null ||
        messageServerId == null ||
        messageServerId == 0 ||
        !_identifiedTypes.contains(a.type.protocolName) ||
        a.fileId == null ||
        a.fileId == 0) {
      return _db.insert('attachments', fields);
    }
    // Push and history requests can complete concurrently.
    return _db.transaction((txn) async {
      if (messageSenderId != null) {
        final owner = await txn.query(
          'messages',
          columns: ['sender_id'],
          where: 'chat_id = ? AND id = ?',
          whereArgs: [chatId, messageServerId],
        );
        if (owner.length != 1 ||
            owner.single['sender_id'] != null &&
                owner.single['sender_id'] != messageSenderId) {
          throw StateError('File owner changed');
        }
      }
      final rows = await txn.query(
        'attachments',
        where:
            'chat_id = ? AND message_server_id = ? AND type = ? AND file_id = ?',
        whereArgs: [chatId, messageServerId, a.type.protocolName, a.fileId],
        orderBy: 'message_local_id IS NOT NULL DESC, rowid_pk DESC',
        limit: 1,
      );
      if (rows.isEmpty) return txn.insert('attachments', fields);
      final old = rows.single;
      final rowId = old['rowid_pk'] as int;
      if (old['message_local_id'] != null) return rowId;
      final changed = _fileMetadata(old, fields)
        ..removeWhere((key, value) => value == old[key]);
      if (changed.isNotEmpty) {
        await txn.update(
          'attachments',
          changed,
          where: 'rowid_pk = ?',
          whereArgs: [rowId],
        );
      }
      return rowId;
    });
  }

  /// Сохранить расшифровку (opcode 202) для attach'а по его rowId.
  Future<void> setAttachTranscription(int rowId, String text) async {
    await _db.update(
      'attachments',
      {'transcription': text},
      where: 'rowid_pk = ?',
      whereArgs: [rowId],
    );
  }

  Future<void> updateAttach(
    int rowId, {
    MaxAttachStatus? status,
    String? token,
    int? fileId,
    String? downloadUrl,
    String? localPath,
    double? progress,
  }) async {
    final values = <String, Object?>{};
    if (status != null) values['status'] = status.name;
    if (status == MaxAttachStatus.uploaded) {
      values.addAll({
        'retry_digest': null,
        'upload_issue': null,
        'http_status': null,
      });
    }
    if (token != null) values['token'] = token;
    if (fileId != null) values['file_id'] = fileId;
    if (downloadUrl != null) values['download_url'] = downloadUrl;
    if (localPath != null) values['local_path'] = localPath;
    if (progress != null) values['progress'] = progress;
    if (values.isEmpty) return;
    await _db.update(
      'attachments',
      values,
      where: 'rowid_pk = ?',
      whereArgs: [rowId],
    );
  }

  /// После того как сервер вернул серверный id сообщения, перенесём связь
  /// attach'ей с локального id на серверный, чтобы они нашлись в истории.
  Future<void> linkAttachesToServerId(String localId, int serverId) async {
    await _db.update(
      'attachments',
      {'message_server_id': serverId},
      where: 'message_local_id = ? AND message_server_id IS NULL',
      whereArgs: [localId],
    );
  }

  Future<List<MaxAttach>> attachesForLocal(String localId) async {
    final r = await _db.query(
      'attachments',
      where: 'message_local_id = ?',
      whereArgs: [localId],
      orderBy: 'rowid_pk ASC',
    );
    return r.map(MaxAttach.fromDbRow).toList();
  }

  Future<List<MaxAttach>> attachesForServer(int serverId) async {
    final r = await _db.query(
      'attachments',
      where: 'message_server_id = ?',
      whereArgs: [serverId],
      orderBy: 'rowid_pk ASC',
    );
    return _visibleAttachments(r).map(MaxAttach.fromDbRow).toList();
  }

  /// Все attach'и чата по типам — для будущего экрана «галерея чата».
  Future<List<MaxAttach>> attachesForChat(
    int chatId, {
    List<MaxAttachType>? types,
  }) async {
    final args = <Object?>[chatId];
    var where = 'chat_id = ?';
    if (types != null && types.isNotEmpty) {
      where += ' AND type IN (${List.filled(types.length, '?').join(',')})';
      args.addAll(types.map((t) => t.protocolName));
    }
    final r = await _db.query(
      'attachments',
      where: where,
      whereArgs: args,
      orderBy: 'created_at DESC, rowid_pk DESC',
    );
    return _visibleAttachments(r).map(MaxAttach.fromDbRow).toList();
  }
}
