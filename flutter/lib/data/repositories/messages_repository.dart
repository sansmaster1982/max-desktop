import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/attachment_name.dart';
import '../../core/attachment_uri.dart';
import '../../core/errors.dart';
import '../local/dark_outbox_policy.dart';
import '../local/database.dart';
import '../local/secure_storage.dart';
import '../max/contact_name.dart';
import '../max/max_client.dart';
import '../max/models/attach.dart';
import '../max/models/chat.dart';
import '../max/models/chat_preview.dart';
import '../max/models/forward_message.dart';
import '../max/models/incoming_message.dart';
import '../max/models/message.dart';
import '../max/models/upload_input.dart';
import '../max/models/wire_int.dart';
import 'retry_file.dart';
import 'upload_repository.dart';

part 'chat_pages.dart';

/// Старые версии удаляли временную запись даже при неудачной загрузке.
class VoiceRecordingMissing implements Exception {
  const VoiceRecordingMissing();
}

class MessagesRepository {
  MessagesRepository({
    this.onNewMessage,
    this.onDesktopMessage,
    this.wantsDesktopPreview,
    required this.client,
    required this.db,
    required this.storage,
    UploadRepository? uploader,
    Future<Directory> Function() voiceCache = getTemporaryDirectory,
    this.retryDelay = const Duration(seconds: 3),
    Logger? logger,
  }) : _log = logger ?? Logger(),
       _voiceCache = voiceCache,
       uploader =
           uploader ?? UploadRepository(client: client, db: db, logger: logger);

  final MaxClient client;
  final Future<void> Function()? onNewMessage;
  final Future<void> Function(int owner, String? preview)? onDesktopMessage;
  final bool Function(int owner)? wantsDesktopPreview;
  final AppDatabase db;
  final SecureStorage storage;
  final UploadRepository uploader;
  final Future<Directory> Function() _voiceCache;
  final _retrying = <String>{};
  final Logger _log;
  static const _uuid = Uuid();
  static const _maxAttempts = 5;
  final Duration retryDelay;
  Timer? _retryTimer;

  StreamSubscription<IncomingMessage>? _pushSub;
  StreamSubscription<MaxConnectionState>? _stateSub;
  StreamSubscription<List<dynamic>>? _syncSub;
  Future<void>? _draining;
  bool _drainAgain = false;
  int _connectionGeneration = 0;
  final _onChat = StreamController<int>.broadcast();
  final _chatPages = _ChatPages();
  bool _syncArchive = false;

  /// Поток id чатов, в которых что-то изменилось.
  Stream<int> get changedChats => _onChat.stream;

  /// The interactive app restores old conversations. A transport-only
  /// consumer (e.g. outbox processing) need not issue history requests.
  Future<void> start({
    bool restoreHistory = false,
    bool syncArchive = false,
  }) async {
    _syncArchive = restoreHistory && syncArchive;
    _pushSub ??= client.incomingStream.listen(
      (message) {
        // Capture eligibility before queuing. A protection change can finish
        // while an earlier message is still being processed.
        final revision = _previewAtReceipt();
        _serial = _serial.then((_) => _onPush(message, revision)).catchError((
          Object e,
        ) {
          _log.w('Push update skipped: ${e.runtimeType}');
        });
      },
      onError: (e) {
        _log.w('push stream error: $e');
      },
    );
    // Подписываемся на состояние транспорта — при выходе в connected
    // дренируем outbox. Установка подписки не блокирует репозиторий.
    _stateSub ??= client.connectionState.listen((s) {
      _cancelRetry();
      if (s == MaxConnectionState.connected) {
        _connectionGeneration++;
        _requestDrain();
        if (restoreHistory) unawaited(restoreLoginHistory());
      }
    });
    // Восстановление входящих медиа из синка чатов (op 19): если живой push
    // (op 128) был пропущен на обрыве, lastMessage с вложением долетит здесь.
    _syncSub ??= client.syncedChatsStream.listen(
      (chats) => unawaited(_onSyncedChats(chats)),
      onError: (e) => _log.w('synced chats stream error: $e'),
    );
    // Гонка: LOGIN мог прислать чаты ДО этой подписки (broadcast их уронил при
    // отсутствии слушателя). Дотягиваем закешированные чаты последнего логина.
    final cachedChats = client.lastSyncedChats;
    if (cachedChats != null && cachedChats.isNotEmpty) {
      await _onSyncedChats(cachedChats);
    }
    // Если на момент start транспорт уже connected — дренаж тоже отложенный.
    if (client.currentState == MaxConnectionState.connected) {
      _requestDrain();
      if (restoreHistory) unawaited(restoreLoginHistory());
    }
  }

  Future<void> stop() async {
    _stopped = true;
    _cancelRetry();
    await _pushSub?.cancel();
    _pushSub = null;
    await _stateSub?.cancel();
    _stateSub = null;
    await _syncSub?.cancel();
    _syncSub = null;
    await _serial;
  }

  Future<List<MaxMessage>> localHistory(int chatId, {int limit = 200}) =>
      db.messages(chatId, limit: limit);

  // SQLite may contain isolated old pushes/attachments. Stepping back from
  // MIN(time_ms) would permanently skip the gap before the newest page.
  final _history = <int, ({int serverId, int oldest, int newest, bool more})>{};
  final _historyFailures = <int>{};
  final _partialLookups = <int>{};
  final _inFlightHistory = <int, Future<List<MaxMessage>>>{};
  final _readingOlder = <int>{};
  final _historyRevision = <int, Object>{};

  /// A same-account send on another device can be silent on this socket.
  /// Read fresh metadata only; never treat a truncated preview as a message.
  Future<({int? id, int time, bool ahead})?> latestRemoteMessage(
    int chatId,
  ) async {
    final owner = client.myProfileId;
    final session = client.callSession;
    final revision = _historyRevision[chatId];
    bool current() =>
        !_stopped &&
        owner != null &&
        owner > 0 &&
        owner == client.myProfileId &&
        session != null &&
        identical(session, client.callSession) &&
        revision == _historyRevision[chatId] &&
        !_inFlightHistory.containsKey(chatId);
    if (!current()) return null;
    final chat = await db.chat(chatId);
    final server = chat?.serverChatId;
    if (chat == null || server == null || chat.isHidden || !current()) {
      return null;
    }
    if (server == 0 &&
        (!chat.isSaved || chat.peerUserId != owner || _savedOwner != owner)) {
      return null;
    }
    final head = await client.latestHistoryHead(server);
    if (head == null || !current()) return null;
    final after = await db.chat(chatId);
    if (!current() ||
        after == null ||
        after.serverChatId != server ||
        after.isHidden) {
      return null;
    }
    // A push for the reply can arrive before we learn of our own send.
    // Only a confirmed history page covers the interval between the two.
    final range = _history[chatId];
    final ahead =
        range == null || range.serverId != server || range.newest < head.time;
    return (id: head.id, time: head.time, ahead: ahead);
  }

  /// Clearing SQLite also invalidates the page boundary and any pending reply.
  Future<void> clearLocalHistory(int chatId) async {
    _historyRevision[chatId] = Object();
    _inFlightHistory.remove(chatId);
    _readingOlder.remove(chatId);
    _history.remove(chatId);
    _historyFailures.remove(chatId);
    _partialLookups.remove(chatId);
    await db.raw.transaction((txn) async {
      for (final table in ['messages', 'attachments', 'history_ranges']) {
        await txn.delete(table, where: 'chat_id = ?', whereArgs: [chatId]);
      }
    });
  }

  bool historyFailed(int chatId) => _historyFailures.contains(chatId);
  bool hasEarlier(int chatId) =>
      _partialLookups.contains(chatId) || _history[chatId]?.more == true;

  Future<List<MaxMessage>> syncHistory(int chatId, {int count = 50}) =>
      _requestHistory(chatId, count, older: false);

  Future<List<MaxMessage>> loadOlder(int chatId, {int count = 50}) =>
      _requestHistory(chatId, count, older: true);

  Future<List<MaxMessage>> _requestHistory(
    int chatId,
    int count, {
    required bool older,
  }) async {
    if (_stopped) return const [];
    final active = _inFlightHistory[chatId];
    if (active != null) {
      if (older == _readingOlder.contains(chatId)) return active;
      // An automatic backfill cannot satisfy a request for new messages.
      final revision = _historyRevision[chatId];
      final generation = _connectionGeneration;
      await active;
      if (_stopped ||
          revision != _historyRevision[chatId] ||
          generation != _connectionGeneration) {
        return const [];
      }
      return _requestHistory(chatId, count, older: older);
    }
    if (older) _readingOlder.add(chatId);
    final task = _readHistory(chatId, count, older: older);
    _inFlightHistory[chatId] = task;
    try {
      return await task;
    } finally {
      if (identical(_inFlightHistory[chatId], task)) {
        _inFlightHistory.remove(chatId);
        _readingOlder.remove(chatId);
      }
    }
  }

  Future<List<MaxMessage>> _readHistory(
    int chatId,
    int count, {
    required bool older,
  }) async {
    final revision = _historyRevision[chatId];
    try {
      final result = await _fetchAndStore(chatId, count: count, older: older);
      if (revision != _historyRevision[chatId]) return const [];
      _historyFailures.remove(chatId);
      return result;
    } catch (error) {
      if (_stopped || revision != _historyRevision[chatId]) return const [];
      _historyFailures.add(chatId);
      _log.i('History unavailable: ${error.runtimeType}');
      return localHistory(chatId);
    }
  }

  Future<List<MaxMessage>> _fetchAndStore(
    int chatId, {
    required int count,
    required bool older,
  }) async {
    final revision = _historyRevision[chatId];
    final myId = await storage.readMyUserId();
    if (_stopped || myId == null || myId <= 0 || myId != client.myProfileId) {
      return const [];
    }
    final generation = _connectionGeneration;
    bool current() =>
        !_stopped &&
        revision == _historyRevision[chatId] &&
        generation == _connectionGeneration &&
        myId == client.myProfileId;

    var route = await _resolveRoute(chatId);
    if (!current()) return const [];
    final peer = route.peerUserId;
    _partialLookups.remove(chatId);
    if (route.chatId == null && peer != null && current()) {
      final more = await findEarlierDialog(chatId, peer);
      route = await _resolveRoute(chatId);
      if (route.chatId == null && more && current()) {
        _partialLookups.add(chatId);
      }
    }
    final reqChatId = route.chatId;
    if (reqChatId == null || !current()) return const [];
    final previous = _history[chatId];
    final sameRoute = previous != null && previous.serverId == reqChatId;
    if (older && sameRoute && !previous.more) return const [];
    final cursor = older && sameRoute ? previous.oldest : null;
    final updatePreview = cursor == null;
    final raw = await client.chatHistory(
      reqChatId,
      fromTimeMs: cursor,
      count: count,
    );
    if (!current() || myId != await storage.readMyUserId()) return const [];
    final chat = await db.chat(chatId);
    if (!current() ||
        chat == null ||
        chat.isHidden ||
        chat.serverChatId != reqChatId ||
        (reqChatId == 0 &&
            (_savedOwner != myId ||
                !chat.isSaved ||
                chat.peerUserId != myId))) {
      return const [];
    }
    int? oldest;
    int? newest;
    final out = <MaxMessage>[];
    int? latestTime;
    String latestPreview = '';
    for (final m in raw) {
      if (!current()) return const [];
      if (reqChatId == 0 &&
          (m['sender'] is! int ||
              m['sender'] != myId ||
              m['id'] is! int ||
              m['id'] == 0 ||
              m.containsKey('chatId') &&
                  (m['chatId'] is! int || m['chatId'] != 0))) {
        continue;
      }
      if (m.containsKey('chatId') && maxWireInt(m['chatId']) != reqChatId) {
        continue;
      }
      final id = maxWireInt(m['id']);
      final sender = maxWireInt(m['sender']);
      if (id == 0 || (id == null && m.containsKey('id'))) continue;
      if (m.containsKey('sender') &&
          (sender == null ||
              sender <= 0 ||
              (chat.isDialog && sender != myId && sender != chat.peerUserId))) {
        continue;
      }
      // A tombstone or service event may omit its ID or sender. Only an
      // explicit match to this chat can anchor such a partial row. The
      // stricter Saved Messages checks above must still pass in full.
      final missingPeer = sender == null && chat.isDialog;
      final attachments = m['attaches'] ?? m['attachments'];
      if ((id == null || missingPeer) &&
          (!m.containsKey('chatId') ||
              !(m['deleted'] == true ||
                  m['removed'] == true ||
                  m['status'] == 'REMOVED' ||
                  m['status'] == 'DELETED' ||
                  isServiceOnly(m['text'], attachments)))) {
        continue;
      }
      final stamp = maxWireInt(m['time']);
      if (stamp != null) {
        if (stamp <= 0 ||
            stamp >= 8640000000000000 ||
            (cursor != null && stamp > cursor)) {
          continue;
        }
        // A page may consist entirely of service/deleted rows. Its boundary
        // still lets us reach earlier history without displaying those rows.
        if (oldest == null || stamp < oldest) oldest = stamp;
        if (newest == null || stamp > newest) newest = stamp;
      }
      if (id == null || missingPeer || _hidden(m)) continue;
      final body = m['text'] is String ? m['text'] as String : '';
      final text = body.isEmpty ? forwardCaption(m) ?? '' : body;
      final attRaw = attachments is List ? attachments : const [];
      if (text.isEmpty && attRaw.isEmpty) continue;
      final preview = chatPreview(text, attRaw);
      final hasMedia = attRaw.any(isDisplayMedia);
      // Older audio echoes sometimes contain only attachment references.
      // Their display fallback must never advance the preview or cursor.
      if (stamp == null && (m.containsKey('time') || !hasMedia)) continue;
      final time = stamp ?? DateTime.now().millisecondsSinceEpoch;
      if (updatePreview &&
          stamp != null &&
          (latestTime == null || time >= latestTime)) {
        latestTime = time;
        latestPreview = preview;
      }
      final dir =
          sender == myId
              ? MessageDirection.outgoing
              : MessageDirection.incoming;
      final msg = MaxMessage(
        id: id,
        chatId: chatId,
        senderId: sender,
        text: text.trim().isEmpty && !hasMedia ? preview : text,
        timeMs: time,
        direction: dir,
      );
      final cid = m['cid'];
      final linked =
          myId == client.myProfileId &&
          m['sender'] is int &&
          sender == myId &&
          cid is int &&
          await db.linkEchoByCid(
            chatId: chatId,
            owner: myId,
            cid: cid,
            serverId: id,
          );
      if (!current()) return const [];
      if (linked) {
        await _mergeMediaLinks(chatId, id, attRaw);
      } else {
        await _storeReceived(msg);
      }
      if (!linked && hasMedia) {
        await _persistAttaches(
          attRaw,
          current: current,
          chatId: chatId,
          messageServerId: id,
          sender: sender,
        );
      }
      out.add(msg);
    }
    if (!current()) return const [];
    if (oldest != null && newest != null) {
      // Reopening/refreshing the same window must not undo pagination. If
      // the latest page is disjoint, traverse the new gap before older rows.
      final overlap =
          sameRoute && oldest <= previous.newest && newest >= previous.oldest;
      final keep = overlap && previous.oldest <= oldest && cursor == null;
      _history[chatId] = (
        serverId: reqChatId,
        oldest: keep ? previous.oldest : oldest,
        newest:
            (overlap || cursor != null) &&
                    previous != null &&
                    previous.newest > newest
                ? previous.newest
                : newest,
        more: keep ? previous.more : cursor == null || oldest < cursor,
      );
    } else if (raw.isEmpty && cursor != null && previous != null) {
      _history[chatId] = (
        serverId: reqChatId,
        oldest: cursor,
        newest: previous.newest,
        more: false,
      );
    } else if (raw.isEmpty) {
      _history.remove(chatId);
    }
    if (_syncArchive && current() && _history.containsKey(chatId)) {
      await _checkpoint(chatId, current);
      if (!current()) return const [];
    }
    if (out.isNotEmpty) {
      if (latestTime != null) {
        await db.updateChatPreview(
          chatId: chatId,
          timeMs: latestTime,
          preview: latestPreview,
        );
      }
      _onChat.add(chatId);
    }
    return out;
  }

  static bool _darkFile(Object? value) =>
      value is String && value.trimRight().toLowerCase().endsWith('.darkm');

  // Outgoing media already has a row. After the temporary upload is removed
  // the confirmed echo may be the only source of a usable URL.
  Future<void> _mergeMediaLinks(int chatId, int? messageId, Object? raw) async {
    if (_stopped || messageId == null || messageId == 0 || raw is! List) return;
    final photos = <Map>[];
    for (final item in raw.whereType<Map>()) {
      final type = item['_type'] ?? item['type'];
      if (type is String && type.toUpperCase() == 'PHOTO') {
        photos.add(item);
        continue;
      }
      if (type is! String || type.toUpperCase() != 'AUDIO') continue;
      final audioId = MaxAttach.serverFileId(MaxAttachType.audio, item);
      if (audioId == null) continue;
      final url = MaxAttach.serverMediaUri(MaxAttachType.audio, item);
      if (url == null ||
          _stopped ||
          _darkFile(url.path) ||
          _darkFile(item['name']) ||
          _darkFile(item['fileName'])) {
        continue;
      }
      try {
        await db.raw.update(
          'attachments',
          {'download_url': url.toString()},
          where:
              'chat_id = ? AND message_server_id = ? AND file_id = ? '
              'AND type = ? AND message_local_id IS NOT NULL',
          whereArgs: [
            chatId,
            messageId,
            audioId,
            MaxAttachType.audio.protocolName,
          ],
        );
      } catch (e) {
        // A metadata cache failure must never resubmit a confirmed send.
        _log.w('Voice playback metadata: ${e.runtimeType}');
      }
    }
    if (_stopped || photos.isEmpty) return;
    try {
      await _mergeSentPhotos(chatId, messageId, photos);
    } catch (e) {
      _log.w('Photo metadata: ${e.runtimeType}');
    }
  }

  Future<void> _mergeSentPhotos(int chatId, int messageId, List<Map> photos) {
    return db.raw.transaction((txn) async {
      final local = await txn.query(
        'attachments',
        where:
            'chat_id = ? AND message_server_id = ? AND type = ? '
            'AND message_local_id IS NOT NULL',
        whereArgs: [chatId, messageId, MaxAttachType.photo.protocolName],
      );
      final changes = <int, Map<String, Object?>>{};
      final ambiguous = <int>{};
      for (final item in photos) {
        if (_darkFile(item['name']) || _darkFile(item['fileName'])) continue;
        final photo = MaxAttach.fromServer(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        final token = photo.token;
        final id = photo.fileId;
        if (id == null &&
            (item['photoId'] ?? item['fileId'] ?? item['id']) != null) {
          continue;
        }
        // The upload supplies a token, but the first echo may only carry
        // a photoId. Never infer the correspondence from album order.
        final matches =
            local.where((row) {
              if (_darkFile(row['file_name']) || _darkFile(row['local_path'])) {
                return false;
              }
              if (row['file_id'] != null &&
                  id != null &&
                  row['file_id'] != id) {
                return false;
              }
              if (token != null && token.isNotEmpty) {
                return row['token'] == token;
              }
              if (id != null && row['file_id'] == id) return true;
              return photos.length == 1 && local.length == 1;
            }).toList();
        if (matches.length != 1) continue;
        final row = matches.single;
        final key = row['rowid_pk'] as int;
        if (changes.containsKey(key)) ambiguous.add(key);
        changes[key] = {
          if (id != null && row['file_id'] == null) 'file_id': id,
          if (photo.downloadUrl != null) 'download_url': photo.downloadUrl,
          if (photo.thumbnailUrl != null) 'thumbnail_url': photo.thumbnailUrl,
        };
      }
      for (final entry in changes.entries) {
        if (_stopped || ambiguous.contains(entry.key) || entry.value.isEmpty) {
          continue;
        }
        await txn.update(
          'attachments',
          entry.value,
          where: 'rowid_pk = ?',
          whereArgs: [entry.key],
        );
      }
    });
  }

  Future<void> _mergeMediaAck(
    int chatId,
    int messageId,
    Map<String, dynamic> response,
  ) async {
    final message = response['message'];
    final nested =
        message is Map ? message['attaches'] ?? message['attachments'] : null;
    await _mergeMediaLinks(
      chatId,
      messageId,
      nested is List && nested.isNotEmpty
          ? nested
          : response['attaches'] ?? response['attachments'],
    );
  }

  Future<void> _persistAttaches(
    List<dynamic> raw, {
    required int chatId,
    required int? sender,
    String? messageLocalId,
    int? messageServerId,
    bool Function()? current,
  }) async {
    for (final r in raw) {
      if (current != null && !current()) return;
      if (r is! Map || !isDisplayMedia(r)) continue;
      final m = r.map((k, v) => MapEntry(k.toString(), v));
      try {
        final a = MaxAttach.fromServer(m);
        if (raw.length == 1 &&
            a.type == MaxAttachType.audio &&
            messageLocalId == null &&
            messageServerId != null &&
            sender != null) {
          await _storeVoice(chatId, messageServerId, sender, a);
          continue;
        }
        await db.insertAttach(
          a,
          chatId: chatId,
          messageLocalId: messageLocalId,
          messageServerId: messageServerId,
          messageSenderId: sender,
        );
      } catch (e) {
        _log.w('persist attach failed: ${e.runtimeType}');
      }
    }
  }

  // A repeated history response may be the first usable ID for a recording
  // stored by an older client. Preserve its local cache and transcription.
  Future<void> _storeVoice(
    int chatId,
    int messageId,
    int sender,
    MaxAttach a,
  ) async {
    if (_stopped || messageId == 0) return;
    await db.raw.transaction((txn) async {
      final owner = await txn.query(
        'messages',
        columns: ['local_id'],
        where: 'chat_id = ? AND id = ? AND sender_id = ?',
        whereArgs: [chatId, messageId, sender],
      );
      if (owner.length != 1 || _stopped) return;
      final rows = await txn.query(
        'attachments',
        where: 'chat_id = ? AND message_server_id = ?',
        whereArgs: [chatId, messageId],
        limit: 2,
      );
      final local = owner.single['local_id'];
      if (rows.isEmpty && local == null) {
        await txn.insert('attachments', {
          ...a.toDbMap(),
          'chat_id': chatId,
          'message_server_id': messageId,
          'created_at': DateTime.now().millisecondsSinceEpoch,
        });
        return;
      }
      if (rows.length != 1 || rows.single['message_local_id'] != local) return;
      final old = MaxAttach.fromDbRow(rows.single);
      if (old.type != MaxAttachType.audio ||
          (old.fileId != null && old.fileId != a.fileId) ||
          (local != null &&
              (old.fileId == null || sender != client.myProfileId))) {
        return;
      }
      for (final voice in [old, a]) {
        if (_darkFile(voice.fileName) ||
            _darkFile(voice.localPath) ||
            _darkFile(Uri.tryParse(voice.downloadUrl ?? '')?.path)) {
          return;
        }
      }
      final fields = {
        if (a.fileId != null) 'file_id': a.fileId,
        if (a.downloadUrl != null) 'download_url': a.downloadUrl,
        if (a.durationMs != null && old.durationMs == null)
          'duration_ms': a.durationMs,
        if (a.size != null && old.size == null) 'size_bytes': a.size,
      };
      if (fields.isEmpty || _stopped) return;
      await txn.update(
        'attachments',
        fields,
        where: 'rowid_pk = ?',
        whereArgs: [old.rowId],
      );
    });
  }

  // A saved dialog is confirmed for this account by its own chat snapshot.
  // Never infer it from a title, a contact, an untyped zero, or a push.
  int? _savedOwner;
  bool _savedRecord(Map row, int owner) {
    final members = row['participants'];
    if (row['id'] is! int ||
        row['id'] != 0 ||
        row['type'] != 'DIALOG' ||
        row['status'] != 'ACTIVE' ||
        _hidden(row) ||
        members is! Map ||
        members.length != 1 ||
        !members.keys.any(
          (k) => k is int && k == owner || k == owner.toString(),
        )) {
      return false;
    }
    final count = row['participantsCount'];
    if (row.containsKey('participantsCount') && (count is! int || count != 1)) {
      return false;
    }
    final last = row['lastMessage'];
    if (last is Map &&
        last.containsKey('chatId') &&
        (last['chatId'] is! int || last['chatId'] != 0)) {
      return false;
    }
    if (last is Map &&
        last.containsKey('sender') &&
        (last['sender'] is! int || last['sender'] != owner)) {
      return false;
    }
    return true;
  }

  Future<void> _checkSaved(MaxChat c) async {
    final owner = await storage.readMyUserId();
    if (_stopped ||
        owner == null ||
        owner <= 0 ||
        c.isHidden ||
        !c.isSaved ||
        c.peerUserId != owner ||
        _savedOwner != owner ||
        client.myProfileId != owner) {
      throw MaxError(
        uiText("MAX не подтвердил «Избранное» для этого аккаунта"),
      );
    }
  }

  Future<({int? chatId, int? peerUserId})> _resolveRoute(int chatId) async {
    final c = await db.chat(chatId);
    if (c == null || c.isHidden) throw MaxError(uiText("Диалог недоступен"));
    if (c.serverChatId == 0) await _checkSaved(c);
    if (c.serverChatId != null) {
      return (chatId: c.serverChatId, peerUserId: null);
    }
    if (c.peerUserId != null) {
      return (chatId: null, peerUserId: c.peerUserId);
    }
    throw MaxError(uiText("Адресат не подтверждён"));
  }

  // Saved history uses chatId = 0. Writes target only the verified owner,
  // never a generic zero-address or a guessed peer.
  Future<({int? chatId, int? peerUserId})> _resolveSendRoute(
    int localId,
  ) async {
    final route = await _resolveRoute(localId);
    if (route.chatId != 0) return route;
    final owner = _savedOwner;
    if (_stopped || owner == null || owner != client.myProfileId) {
      throw MaxError(uiText("Изменился аккаунт"));
    }
    return (chatId: null, peerUserId: owner);
  }

  Future<int> _confirmedChatId(int localId) async {
    final route = await _resolveRoute(localId);
    final id = route.chatId;
    if (id == null) {
      throw MaxError(uiText("У диалога пока нет адреса на сервере"));
    }
    return id;
  }

  // op 64 may return a nested message or a flat messageId and attachments.
  // Never attach a URL or link an outbox row to a conflicting echo. Missing
  // metadata can be filled by a later push without repeating the send.
  int? _serverMsgId(
    Map<String, dynamic> res, {
    required ({int? chatId, int? peerUserId}) route,
    required int owner,
    required int cid,
  }) {
    final m = res['message'];
    final chat = res['chat'];
    final expectedChat = route.peerUserId == owner ? 0 : route.chatId;
    int? confirmedChat = expectedChat;
    for (final value in [
      res['chatId'],
      if (chat is Map) chat['id'],
      if (m is Map) m['chatId'],
    ]) {
      if (value == null) continue;
      final id = maxWireInt(value);
      if (id == null ||
          (id == 0 && (value is! int || expectedChat != 0)) ||
          (confirmedChat != null && confirmedChat != id)) {
        return null;
      }
      confirmedChat = id;
    }
    for (final row in [res, if (m is Map) m]) {
      if (row['sender'] != null && maxWireInt(row['sender']) != owner ||
          row['cid'] != null && maxWireInt(row['cid']) != cid) {
        return null;
      }
    }
    int? messageId;
    for (final value in [
      res['messageId'],
      if (m is Map) m['id'],
      if (m is Map) m['messageId'],
    ]) {
      if (value == null) continue;
      final id = maxWireInt(value);
      if (id == null || id == 0 || (messageId != null && messageId != id)) {
        return null;
      }
      messageId = id;
    }
    return messageId;
  }

  /// Достать серверный chatId из ответа op 64 (ключ не подтверждён — перебор
  /// источников) и записать маршрут на ту же локальную строку, БЕЗ переноса
  /// данных: id строки не меняется, UI/провайдеры остаются на месте.
  Future<void> _reconcileServerChatId(
    Map<String, dynamic> res,
    ({int? chatId, int? peerUserId}) route,
    int localChatId, {
    required int owner,
    required int cid,
  }) async {
    final peer = route.peerUserId;
    if (peer == null || peer == owner || owner != client.myProfileId) {
      return;
    }
    // Only bind the new route to an ACK for this sender and this send.
    // _serverMsgId checks all supplied chat IDs for agreement as wire integers.
    final messageId = _serverMsgId(res, route: route, owner: owner, cid: cid);
    if (messageId == null ||
        res['error'] != null ||
        (res['userId'] != null && maxWireInt(res['userId']) != peer)) {
      return;
    }
    final chatObj = res['chat'];
    final m = res['message'];
    final serverId = maxWireInt(
      res['chatId'] ??
          (chatObj is Map ? chatObj['id'] : null) ??
          (m is Map ? m['chatId'] : null),
    );
    if (serverId == null || serverId == 0) return;
    // Push может уже записывать эхо в отдельный чат. Дождёмся всей
    // операции, а следующие push увидят подтверждённый маршрут.
    final task = _serial.then((_) async {
      if (await storage.readMyUserId() != owner ||
          _stopped ||
          owner <= 0 ||
          client.myProfileId != owner) {
        return;
      }
      await db.confirmDialogRoute(
        localId: localChatId,
        serverId: serverId,
        peer: peer,
        owner: owner,
        messageId: messageId,
        cid: cid,
      );
    });
    _serial = task.catchError((Object e) {
      _log.w('Dialog route skipped: ${e.runtimeType}');
    });
    await task;
  }

  // A reference-only ACK can arrive before a complete push or history row.
  // Enrich only that placeholder, without replacing a newer message or reply.
  Future<void> _storeReceived(MaxMessage message) async {
    await db.insertMessage(message);
    if (message.id != null &&
        message.senderId != null &&
        message.text.startsWith('$forwardLabel\n')) {
      await db.raw.update(
        'messages',
        {'text': message.text},
        where:
            'id=? AND chat_id=? AND sender_id=? AND text=? '
            'AND dm_binding IS NULL AND edited_at IS NULL',
        whereArgs: [message.id, message.chatId, message.senderId, forwardLabel],
      );
    }
  }

  /// Forward by server reference only. Never enqueue a plaintext fallback,
  /// re-upload a file or retry an ambiguous write.
  Future<void> forwardMessage({
    required int sourceChatId,
    required int messageId,
    required int targetChatId,
    required bool Function() current,
  }) async {
    final unavailable = MaxError(
      uiText("Пересылка этого сообщения недоступна."),
    );
    final unknown = MaxError(
      uiText("MAX не подтвердил пересылку. Проверьте чат перед повтором."),
    );
    final owner = await storage.readMyUserId();
    if (_stopped ||
        owner == null ||
        owner <= 0 ||
        client.myProfileId != owner ||
        messageId == 0 ||
        !current()) {
      throw unavailable;
    }
    final leases = <String>{};
    final bindings = <int, String>{};
    try {
      for (final id in {sourceChatId, targetChatId}) {
        final binding = await darkBindingFor(owner, id);
        if (binding == null) throw unavailable;
        if (!leases.contains(binding)) {
          if (!DarkOutboxPolicy.beginDelivery(binding)) throw unavailable;
          leases.add(binding);
          if (await storage.darkRequired(binding)) throw unavailable;
        }
        bindings[id] = binding;
      }
      final rows = await db.raw.rawQuery(
        '''
        SELECT m.text, a.file_name, a.local_path
        FROM messages m LEFT JOIN attachments a ON a.chat_id = m.chat_id
          AND (a.message_server_id = m.id OR a.message_local_id = m.local_id)
        WHERE m.id = ? AND m.chat_id = ? AND m.dm_binding IS NULL
          AND m.status IN ('sent','delivered','read')
          AND (m.direction = 'incoming' OR m.sender_id = ?)
      ''',
        [messageId, sourceChatId, owner],
      );
      if (rows.isEmpty ||
          isDarkText(rows.first['text'] as String) ||
          rows.first['text'] == protectedForwardLabel ||
          rows.any(
            (r) => _darkFile(r['file_name']) || _darkFile(r['local_path']),
          )) {
        throw unavailable;
      }
      final serverSource = await _confirmedChatId(sourceChatId);
      final route = await _resolveSendRoute(targetChatId);
      final target = await db.chat(targetChatId);
      if (target == null || target.isHidden) throw unavailable;
      final peer =
          target.isGroup || target.isChannel ? null : target.peerUserId;
      final request = ForwardMessageRequest(
        sourceChatId: serverSource,
        messageId: messageId,
        cid: DateTime.now().microsecondsSinceEpoch,
        chatId: peer == null ? route.chatId : null,
        peerUserId: peer,
      );
      for (final entry in bindings.entries) {
        if (await darkBindingFor(owner, entry.key) != entry.value) {
          throw unavailable;
        }
      }
      if (await storage.readMyUserId() != owner ||
          _stopped ||
          client.myProfileId != owner ||
          !current()) {
        throw unavailable;
      }
      final result = await client.forwardMessage(request);
      final confirmed = request.confirmedMessage(
        result,
        owner: owner,
        expectedChat: target.serverChatId,
      );
      if (await storage.readMyUserId() != owner ||
          _stopped ||
          client.myProfileId != owner ||
          _hidden(confirmed)) {
        throw unknown;
      }
      await _reconcileServerChatId(
        result,
        route,
        targetChatId,
        owner: owner,
        cid: request.cid,
      );
      final destination = await db.chat(targetChatId);
      if (destination == null ||
          destination.isHidden ||
          destination.serverChatId != result['chatId'] ||
          destination.peerUserId != target.peerUserId ||
          _stopped ||
          client.myProfileId != owner) {
        throw unknown;
      }
      final id = confirmed['id'] as int;
      final stamp = confirmed['time'];
      final message = MaxMessage(
        id: id,
        chatId: targetChatId,
        senderId: owner,
        direction: MessageDirection.outgoing,
        text: forwardCaption(confirmed) ?? forwardLabel,
        timeMs:
            stamp is int && stamp > 0 && stamp < 8640000000000000
                ? stamp
                : DateTime.now().millisecondsSinceEpoch,
      );
      await _storeReceived(message);
      final stored = await db.messageById(id);
      if (stored == null ||
          stored.chatId != targetChatId ||
          stored.senderId != owner ||
          stored.direction != MessageDirection.outgoing) {
        throw unknown;
      }
      await db.updateChatPreview(
        chatId: targetChatId,
        timeMs: stored.timeMs,
        preview: stored.text,
      );
      _onChat.add(targetChatId);
    } finally {
      for (final binding in leases) {
        DarkOutboxPolicy.endDelivery(binding);
      }
    }
  }

  // The profile can be closed while SQLite or secure storage is awaiting I/O.
  // Check at both boundaries: before queueing and immediately before transport.
  int _requireSender(int? owner) {
    if (_stopped ||
        owner == null ||
        owner <= 0 ||
        client.myProfileId != owner) {
      throw MaxError(uiText("Изменился аккаунт"));
    }
    return owner;
  }

  Future<MaxMessage> sendText(
    int chatId,
    String text, {
    String? darkBinding,
    int? replyToId,
    String? replyToPreview,
  }) async {
    if (text.trim().isEmpty) {
      // Пустой текст сервер отвергает (proto.payload) и рвёт соединение.
      throw ArgumentError(uiText("Пустое сообщение"));
    }
    final destination = await db.chat(chatId);
    if (destination?.serverChatId == 0) await _checkSaved(destination!);
    final myId = _requireSender(await storage.readMyUserId());
    final localId = _uuid.v4();
    final pending = MaxMessage(
      chatId: chatId,
      senderId: myId,
      text: text,
      timeMs: DateTime.now().millisecondsSinceEpoch,
      direction: MessageDirection.outgoing,
      status: MessageStatus.pending,
      localId: localId,
      replyToId: replyToId,
      replyToPreview: replyToPreview,
    );
    // Сервер может прислать эхо раньше, чем завершится запрос отправки.
    final cid = DateTime.now().microsecondsSinceEpoch;
    await db.insertMessage(pending, cid: cid, darkBinding: darkBinding);
    await db.updateChatPreview(
      chatId: chatId,
      timeMs: pending.timeMs,
      preview: chatPreview(text, null),
    );
    _onChat.add(chatId);

    final generation = _connectionGeneration;
    try {
      final route = await _resolveSendRoute(chatId);
      _requireSender(myId);
      final res = await client.sendMessage(
        chatId: route.chatId,
        peerUserId: route.peerUserId,
        text: text,
        replyToId: replyToId,
        cid: cid,
      );
      final serverId = _serverMsgId(res, route: route, owner: myId, cid: cid);
      await _reconcileServerChatId(res, route, chatId, owner: myId, cid: cid);
      await db.updateMessageByLocalId(
        localId,
        serverId: serverId,
        status: MessageStatus.sent,
        cid: cid,
      );
      _onChat.add(chatId);
      return pending.copyWith(id: serverId, status: MessageStatus.sent);
    } on MaxNotConnected catch (e) {
      _log.i('sendText offline, queued: $e');
      await _enqueueAfterDrop(pending, generation);
      _onChat.add(chatId);
      return pending;
    } on MaxTimeout catch (e) {
      _log.i('sendText timeout, queued: $e');
      await _enqueueAfterDrop(pending, generation);
      _onChat.add(chatId);
      return pending;
    } on MaxRejected catch (e) {
      // permanent (user.not.found и т.п.) → rejected, не повторяем;
      // транзиентный (throttle/flood) → failed, можно повторить руками.
      _log.w('sendText rejected: $e');
      final st = e.isPermanent ? MessageStatus.rejected : MessageStatus.failed;
      return _finishFailure(pending, st);
    } catch (e) {
      _log.w('sendText failed: $e');
      return _finishFailure(pending, MessageStatus.failed);
    }
  }

  /// Отправить сообщение с одним или несколькими вложениями. Каждый
  /// [UploadInput] сначала аплоадится через [UploadRepository], затем все
  /// собранные attach-payload передаются в `sendMessage`. Прогресс
  /// конкретного файла эмитится через [onProgress] с его индексом.
  ///
  /// При обрыве связи сохраняем только проверяемые документы. Подтверждённые
  /// вложения остаются uploaded и не загружаются повторно.
  Future<MaxMessage> sendMedia(
    int chatId,
    List<UploadInput> inputs, {
    String? darkBinding,
    String text = '',
    int? replyToId,
    void Function(int attachIndex, double progress)? onProgress,
  }) async {
    if (inputs.isEmpty) {
      throw ArgumentError('sendMedia requires at least one input');
    }

    final destination = await db.chat(chatId);
    if (destination?.serverChatId == 0) await _checkSaved(destination!);
    final myId = _requireSender(await storage.readMyUserId());
    final localId = _uuid.v4();
    final pending = MaxMessage(
      chatId: chatId,
      senderId: myId,
      text: text,
      timeMs: DateTime.now().millisecondsSinceEpoch,
      direction: MessageDirection.outgoing,
      status: MessageStatus.pending,
      localId: localId,
      replyToId: replyToId,
    );
    final cid = DateTime.now().microsecondsSinceEpoch;
    await db.insertMessage(pending, cid: cid, darkBinding: darkBinding);

    // Создаём attach-строки в статусе uploading.
    final attachRowIds = <int>[];
    final digests = <String?>[];
    for (final input in inputs) {
      final fileSize = await _safeSize(input.path);
      // Bind every item in the batch to the selected bytes before uploading
      // any of it. In Dark Message these are already encrypted envelopes.
      digests.add(await retryFileDigest(input.path, fileSize));
      final draft = MaxAttach(
        type: input.type,
        status: MaxAttachStatus.uploading,
        mimeType: input.mimeType,
        size: fileSize,
        width: input.width,
        height: input.height,
        durationMs: input.durationMs,
        localPath: input.path,
        fileName: input.fileName,
      );
      final rowId = await db.insertAttach(
        draft,
        chatId: chatId,
        messageLocalId: localId,
      );
      attachRowIds.add(rowId);
    }

    await db.updateChatPreview(
      chatId: chatId,
      timeMs: pending.timeMs,
      preview: chatPreview(text, inputs),
    );
    _onChat.add(chatId);

    // Последовательный upload.
    final uploaded = <MaxAttach>[];
    final uploadGeneration = _connectionGeneration;
    for (var i = 0; i < inputs.length; i++) {
      try {
        if (inputs[i].type == MaxAttachType.file && digests[i] == null) {
          throw UploadError(
            uiText("Файл недоступен"),
            issue: UploadIssue.missing,
          );
        }
        if (destination?.serverChatId == 0) await _checkSaved(destination!);
        _requireSender(myId);
        // A socket can already exist while LOGIN is still in progress. Wait
        // for an authenticated connection before asking for any upload tickets.
        if (client.currentState != MaxConnectionState.connected) {
          throw const MaxNotConnected('offline');
        }
        final a = await uploader.upload(
          inputs[i],
          attachRowIds[i],
          onProgress: (p) => onProgress?.call(i, p),
        );
        if (inputs[i] is TemporaryUploadInput) {
          await _forgetTemporaryPath(attachRowIds[i], inputs[i].path);
        }
        uploaded.add(a);
        _onChat.add(chatId);
      } catch (e) {
        final issue = classifyUploadError(e);
        _log.w('sendMedia upload: ${issue.name}');
        final queue =
            issue.transient && digests.skip(i).every((d) => d != null);
        await db.interruptUpload(
          localId: localId,
          chatId: chatId,
          issue: issue,
          httpStatus: e is UploadError ? e.httpStatus : null,
          remaining: {
            for (var j = i; j < inputs.length; j++) attachRowIds[j]: digests[j],
          },
          queue: queue,
        );
        if (queue) _wakeAfterDrop(uploadGeneration);
        for (final item in inputs.skip(i).whereType<TemporaryUploadInput>()) {
          item.keepForRetry();
        }
        _onChat.add(chatId);
        return pending.copyWith(
          status: queue ? MessageStatus.pending : MessageStatus.failed,
          attaches: await db.attachesForLocal(localId),
        );
      }
    }

    // Все файлы загружены — собираем payload и шлём sendMessage.
    final attachesPayload = uploaded
        .map((a) => a.toServerPayload())
        .toList(growable: false);
    final generation = _connectionGeneration;
    try {
      final route = await _resolveSendRoute(chatId);
      _requireSender(myId);
      final res = await client.sendMessage(
        chatId: route.chatId,
        peerUserId: route.peerUserId,
        text: text,
        attaches: attachesPayload,
        replyToId: replyToId,
        cid: cid,
      );
      final serverId = _serverMsgId(res, route: route, owner: myId, cid: cid);
      await _reconcileServerChatId(res, route, chatId, owner: myId, cid: cid);
      await db.updateMessageByLocalId(
        localId,
        serverId: serverId,
        status: MessageStatus.sent,
        cid: cid,
      );
      if (serverId != null) {
        await db.linkAttachesToServerId(localId, serverId);
        await _mergeMediaAck(chatId, serverId, res);
      }
      await db.updateChatPreview(
        chatId: chatId,
        timeMs: pending.timeMs,
        preview: chatPreview(text, uploaded),
      );
      _onChat.add(chatId);
      return pending.copyWith(
        id: serverId,
        status: MessageStatus.sent,
        attaches: uploaded,
      );
    } on MaxNotConnected catch (e) {
      // Файл УЖЕ залит (token в attachments). Не теряем его — кладём в очередь,
      // op 64 до-отправится на reconnect с тем же токеном, без повторной заливки.
      _log.i('sendMedia offline after upload, queued for retry: $e');
      await _enqueueAfterDrop(pending, generation);
      _onChat.add(chatId);
      return pending.copyWith(
        status: MessageStatus.pending,
        attaches: uploaded,
      );
    } on MaxTimeout catch (e) {
      _log.i('sendMedia timeout after upload, queued for retry: $e');
      await _enqueueAfterDrop(pending, generation);
      _onChat.add(chatId);
      return pending.copyWith(
        status: MessageStatus.pending,
        attaches: uploaded,
      );
    } on MaxRejected catch (e) {
      _log.w('sendMedia rejected: $e');
      final st = e.isPermanent ? MessageStatus.rejected : MessageStatus.failed;
      return _finishFailure(pending.copyWith(attaches: uploaded), st);
    } catch (e) {
      _log.w('sendMedia sendMessage failed: ${e.runtimeType}');
      return _finishFailure(
        pending.copyWith(attaches: uploaded),
        MessageStatus.failed,
      );
    }
  }

  Future<int?> _safeSize(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return null;
    }
  }

  /// As in the desktop client, AUDIO uses FILE_DOWNLOAD (88), while
  /// VIDEO and VIDEO_MSG use VIDEO_PLAY (83). A dialog opened from contacts
  /// can have the peer user ID as local key. Never send that key as chatId.
  Future<Map<String, dynamic>> playbackInfo(
    MaxAttach a, {
    required int owner,
    required int chatId,
    required int? messageId,
  }) async {
    final id = a.fileId;
    final audio = a.type == MaxAttachType.audio;
    if (id == null ||
        id == 0 ||
        (audio && (messageId == null || messageId == 0)) ||
        (!audio &&
            a.type != MaxAttachType.video &&
            a.type != MaxAttachType.videoMsg)) {
      throw MaxError(uiText("Не удалось определить запись"));
    }
    final epoch = client.connectionEpoch;
    void checkAccount() {
      if (_stopped ||
          owner <= 0 ||
          client.myProfileId != owner ||
          client.connectionEpoch != epoch ||
          client.currentState != MaxConnectionState.connected) {
        throw MaxError(uiText("Сеанс изменился"));
      }
    }

    checkAccount();
    if (await storage.readMyUserId() != owner) {
      throw MaxError(uiText("Изменился аккаунт"));
    }
    final serverChatId = await _confirmedChatId(chatId);
    checkAccount();
    final info =
        audio
            ? await client.requestFileDownload(
              fileId: id,
              chatId: serverChatId,
              messageId: messageId!,
            )
            : await client.requestVideoPlay(
              videoId: id,
              chatId: serverChatId,
              messageId: messageId,
              token: a.token,
            );
    checkAccount();
    return info;
  }

  /// Скачать вложение в локальный кеш. Возвращает абсолютный путь к файлу
  /// или null, если файл нельзя достать (нет fileId, сетевая ошибка).
  ///
  /// Кеш-хит: если `a.localPath` существует на диске — отдаём его без
  /// похода на сервер. URL запрашивается через opcode 83 (video) или 88
  /// (всё остальное). Прогресс эмитится в БД каждые 64KB; после успеха
  /// статус становится `downloaded`, путь и downloadUrl сохраняются.
  Future<String?> downloadAttach(
    MaxAttach a, {
    required int chatId,
    required int messageId,
  }) async {
    final existingPath = a.localPath;
    if (existingPath != null) {
      try {
        if (await File(existingPath).exists()) return existingPath;
      } catch (_) {
        // упало stat — продолжаем как cache miss
      }
    }
    final fileId = a.fileId;
    if (fileId == null) return null;
    final rowId = a.rowId;

    Future<void> setStatus(MaxAttachStatus s, {double? progress}) async {
      if (rowId == null) return;
      await db.updateAttach(rowId, status: s, progress: progress);
    }

    try {
      await setStatus(MaxAttachStatus.downloading, progress: 0);

      // Получаем актуальный URL у сервера.
      final Map<String, dynamic> res;
      if (a.type == MaxAttachType.video) {
        res = await client.requestVideoPlay(
          videoId: fileId,
          chatId: await _confirmedChatId(chatId),
          messageId: messageId,
          token: a.token,
        );
      } else {
        res = await client.requestFileDownload(
          fileId: fileId,
          chatId: await _confirmedChatId(chatId),
          messageId: messageId,
        );
      }
      final url = trustedAttachmentUri(res['url']);
      if (url == null) {
        _log.w('Missing or unsupported download endpoint');
        await setStatus(MaxAttachStatus.failed);
        return null;
      }

      final mediaDir = Directory(p.join(p.dirname(db.raw.path), 'maxim_media'));
      if (!await mediaDir.exists()) {
        await mediaDir.create(recursive: true);
      }
      final safeName = attachmentName(a.fileName);
      final outPath = p.join(mediaDir.path, '${fileId}_$safeName');

      // Стримим GET в файл; прогресс каждые 64KB.
      final httpClient = http.Client();
      try {
        final request = http.Request('GET', url)..followRedirects = false;
        final response = await httpClient
            .send(request)
            .timeout(const Duration(seconds: 40));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          _log.w('downloadAttach: HTTP ${response.statusCode}');
          await setStatus(MaxAttachStatus.failed);
          return null;
        }
        final total = response.contentLength;
        final out = File(outPath);
        final sink = out.openWrite();
        var received = 0;
        var sinceEmit = 0;
        const emitEvery = 64 * 1024;
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            received += chunk.length;
            sinceEmit += chunk.length;
            if (sinceEmit >= emitEvery && total != null && total > 0) {
              sinceEmit = 0;
              final p01 = (received / total).clamp(0.0, 1.0);
              if (rowId != null) {
                await db.updateAttach(rowId, progress: p01);
              }
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (rowId != null) {
          await db.updateAttach(
            rowId,
            status: MaxAttachStatus.downloaded,
            localPath: outPath,
            progress: 1.0,
          );
        }
        _onChat.add(chatId);
        return outPath;
      } finally {
        httpClient.close();
      }
    } catch (e) {
      _log.w('downloadAttach failed: ${e.runtimeType}');
      await setStatus(MaxAttachStatus.failed);
      return null;
    }
  }

  // Новое соединение могло успеть проверить очередь до завершения старого RPC.
  Future<void> _enqueueAfterDrop(MaxMessage pending, int generation) async {
    await db.enqueueOutbox(
      localId: pending.localId!,
      chatId: pending.chatId,
      text: pending.text,
    );
    _wakeAfterDrop(generation);
  }

  void _wakeAfterDrop(int generation) {
    if (generation != _connectionGeneration) {
      _requestDrain();
    } else {
      // A timeout can leave a healthy socket without a new connected event.
      _scheduleRetry(0);
    }
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _scheduleRetry(int attempts) {
    if (_stopped ||
        _retryTimer != null ||
        client.currentState != MaxConnectionState.connected) {
      return;
    }
    _retryTimer = Timer(retryDelay * (1 << attempts), () {
      _retryTimer = null;
      if (!_stopped && client.currentState == MaxConnectionState.connected) {
        _requestDrain();
      }
    });
  }

  // Returns true when the queue can proceed to the next item.
  Future<bool> _afterTransportFailure(
    String localId,
    int chatId,
    int owner,
    int attempts,
  ) async {
    await _serial;
    if (_stopped || client.myProfileId != owner) return false;
    if (await db.pendingOutboxCid(localId, chatId, owner) == null) return true;
    if (_stopped ||
        client.myProfileId != owner ||
        client.currentState != MaxConnectionState.connected) {
      return false;
    }
    if (attempts + 1 >= _maxAttempts) {
      await _failQueued(localId, chatId);
      return true;
    }
    await db.incOutboxAttempts(localId);
    _scheduleRetry(attempts + 1);
    return false;
  }

  Future<void> _failQueued(
    String localId,
    int chatId, {
    MessageStatus status = MessageStatus.failed,
  }) async {
    await db.failOutbox(localId, chatId, status);
    _onChat.add(chatId);
  }

  // Подтверждение через push имеет приоритет над запоздавшей ошибкой RPC.
  Future<int> _changeUnconfirmed(
    String localId,
    MessageStatus to, {
    MessageStatus from = MessageStatus.pending,
  }) => db.raw.update(
    'messages',
    {'status': to.name},
    where: 'local_id=? AND id IS NULL AND direction=? AND status=?',
    whereArgs: [localId, MessageDirection.outgoing.name, from.name],
  );

  Future<MaxMessage> _finishFailure(
    MaxMessage pending,
    MessageStatus status,
  ) async {
    final changed = await _changeUnconfirmed(pending.localId!, status);
    _onChat.add(pending.chatId);
    if (changed == 0) {
      final rows = await db.raw.query(
        'messages',
        where: 'local_id=? AND chat_id=? AND id IS NOT NULL',
        whereArgs: [pending.localId, pending.chatId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        return MaxMessage.fromDbRow(
          rows.first,
        ).copyWith(attaches: pending.attaches);
      }
    }
    return pending.copyWith(status: status);
  }

  void _requestDrain() {
    if (_stopped) return;
    if (_draining != null) {
      _drainAgain = true;
    } else {
      unawaited(drainOutbox());
    }
  }

  Future<void> drainOutbox() => _draining ??= _runDrain();

  Future<String?> darkBindingFor(int owner, int chatId, {int? hint}) async {
    final chat = await db.chat(chatId);
    if ((chat == null && hint == null) || chat?.isHidden == true) return null;
    final group = chat?.isGroup == true || chat?.isChannel == true;
    final peer = chat?.peerUserId ?? hint;
    if (hint != null && (group || peer != hint)) return null;
    try {
      final aliases =
          !group && peer != null
              ? (await db.dialogsForPeer(
                peer,
                includeHidden: true,
              )).map((row) => row.id)
              : const <int>[];
      return await storage.darkBinding(
        owner,
        chatId,
        group,
        peer,
        aliases: aliases,
      );
    } catch (_) {
      // A provisional dialog, a keychain error or conflicting policies
      // cannot authorize an ordinary retry.
      return null;
    }
  }

  /// Called under the same policy lock as retries, before a verifier changes.
  Future<void> holdUnprotected(int chatId, String binding) async {
    final owner = await storage.readMyUserId();
    final chat = await db.chat(chatId);
    if (owner == null ||
        owner <= 0 ||
        chat == null ||
        await darkBindingFor(owner, chatId) != binding ||
        _stopped ||
        client.myProfileId != owner) {
      throw StateError(uiText("Диалог изменился"));
    }
    final changed = await db.holdUnprotected(
      owner: owner,
      chatId: chatId,
      binding: binding,
      peer: chat.isGroup || chat.isChannel ? null : chat.peerUserId,
    );
    for (final id in changed) {
      _onChat.add(id);
    }
  }

  Future<void> _runDrain() async {
    // Установить _draining до первого прохода, в том числе при остановке.
    await Future<void>.value();
    try {
      while (!_stopped) {
        _drainAgain = false;
        await _drainOnce();
        if (!_drainAgain) break;
      }
    } catch (e) {
      if (!_stopped) _log.w('Outbox paused: ${e.runtimeType}');
    } finally {
      _draining = null;
    }
  }

  bool _confirmedAttachment(MaxAttach a) =>
      a.status == MaxAttachStatus.uploaded &&
      ((a.token?.isNotEmpty ?? false) ||
          (a.fileId != null &&
              a.fileId != 0 &&
              a.type != MaxAttachType.photo &&
              a.type != MaxAttachType.sticker));

  bool _canResumeUpload(MaxAttach a) =>
      (a.status == MaxAttachStatus.failed ||
          a.status == MaxAttachStatus.waiting) &&
      a.rowId != null &&
      a.localPath != null &&
      (a.size ?? 0) > 0 &&
      a.retryDigest != null &&
      a.fileId == null &&
      a.token == null;

  UploadInput _retryInput(MaxAttach a, File copy) => UploadInput(
    path: copy.path,
    type: a.type,
    fileName: a.fileName,
    mimeType: a.mimeType,
    width: a.width,
    height: a.height,
    durationMs: a.durationMs,
  );

  /// Runs under the original chat's delivery lease. Neither the extension
  /// nor the path can turn an ordinary file into a protected attachment.
  Future<bool> _resumeUploads(
    int owner,
    int chatId,
    String localId,
    String binding,
    ({int? chatId, int? peerUserId}) route,
    List<MaxAttach> files,
  ) async {
    if (!files.every(
      (a) =>
          _confirmedAttachment(a) ||
          (a.status == MaxAttachStatus.waiting && _canResumeUpload(a)),
    )) {
      await _failQueued(localId, chatId);
      return false;
    }
    for (final a in files.where((a) => a.status == MaxAttachStatus.waiting)) {
      final row = a.rowId!;
      if (_stopped ||
          client.myProfileId != owner ||
          await db.pendingOutboxCid(localId, chatId, owner) == null) {
        return false;
      }
      try {
        final temporary = await _temporaryRetryFile(a);
        final done = await withVerifiedRetryFile<bool>(
          a.localPath!,
          a.size!,
          a.retryDigest!,
          (copy) async {
            // Copying a large file can outlast both the socket and the chat.
            await _serial;
            if (_stopped ||
                await storage.readMyUserId() != owner ||
                await darkBindingFor(owner, chatId) != binding ||
                await _resolveSendRoute(chatId) != route) {
              return false;
            }
            final current = await db.raw.query(
              'attachments',
              columns: ['rowid_pk'],
              where:
                  'rowid_pk=? AND message_local_id=? AND chat_id=? AND '
                  'message_server_id IS NULL AND status=? AND retry_digest=?',
              whereArgs: [
                row,
                localId,
                chatId,
                MaxAttachStatus.waiting.name,
                a.retryDigest,
              ],
            );
            if (current.length != 1 ||
                await db.pendingOutboxCid(localId, chatId, owner) == null ||
                _stopped ||
                client.myProfileId != owner ||
                client.currentState != MaxConnectionState.connected) {
              return false;
            }
            await uploader.upload(_retryInput(a, copy), row);
            return true;
          },
        );
        if (!done) return false;
        if (temporary != null) await _releaseTemporaryFile(row, temporary);
        _onChat.add(chatId);
      } catch (error) {
        final issue =
            error is RetryFileMissing || error is VoiceRecordingMissing
                ? UploadIssue.missing
                : error is RetryFileCacheError
                ? UploadIssue.cache
                : classifyUploadError(error);
        await db.raw.update(
          'attachments',
          {
            'upload_issue': issue.name,
            'http_status': error is UploadError ? error.httpStatus : null,
          },
          where: 'rowid_pk=? AND status=? AND message_server_id IS NULL',
          whereArgs: [row, MaxAttachStatus.waiting.name],
        );
        if (issue.transient) rethrow;
        await _failQueued(localId, chatId);
        return false;
      }
    }
    return true;
  }

  /// Retry only transport interruptions. A fresh connection can wake the
  /// queue before the timer fires. A refusal requires a user decision.
  Future<void> _drainOnce() async {
    // LOGIN и первые push могут уже подтверждать сообщения из очереди.
    await _serial;
    final owner = await storage.readMyUserId();
    if (_stopped ||
        owner == null ||
        owner <= 0 ||
        owner != client.myProfileId ||
        client.currentState != MaxConnectionState.connected) {
      return;
    }
    final rows = await db.dequeueOutbox();
    for (final row in rows) {
      if (_stopped) return;
      final localId = row['local_id'] as String;
      final chatId = (row['chat_id'] as num).toInt();
      final text = row['text'] as String;
      final attempts = (row['attempts'] as num?)?.toInt() ?? 0;
      // Уже залитые вложения сообщения (token в attachments, привязка по
      // message_local_id) — подкладываем в op 64 БЕЗ повторной заливки.
      // Это и делает фото-отправку устойчивой к обрыву после upload.
      var localAttaches = await db.attachesForLocal(localId);
      String? lease;
      try {
        await _serial;
        final binding = await darkBindingFor(owner, chatId);
        if (binding == null ||
            !DarkOutboxPolicy.beginDelivery(binding, resume: _requestDrain)) {
          continue;
        }
        lease = binding;
        final bool required;
        try {
          required = await storage.darkRequired(binding);
          if (await storage.readMyUserId() != owner) return;
        } catch (_) {
          // Keychain unavailable or inconsistent. Preserve row and attempts.
          continue;
        }
        final message = await db.raw.query(
          'messages',
          columns: ['reply_to_id', 'dm_binding', 'text'],
          where: 'local_id=? AND chat_id=? AND sender_id=?',
          whereArgs: [localId, chatId, owner],
          limit: 1,
        );
        if (message.isEmpty || message.single['text'] != text) continue;
        // Only the local encrypted send path can set dm_binding. Neither a
        // packet-looking string nor a .darkm extension is evidence.
        final source = message.single['dm_binding'];
        if (source != null && source != binding ||
            required &&
                (source == null || message.single['reply_to_id'] != null)) {
          await db.holdUnprotected(
            owner: owner,
            chatId: chatId,
            binding: binding,
            localId: localId,
          );
          _onChat.add(chatId);
          continue;
        }
        final route = await _resolveSendRoute(chatId);
        if (await darkBindingFor(owner, chatId) != binding) continue;
        if (localAttaches.any((a) => a.status == MaxAttachStatus.waiting)) {
          // Only FILE envelopes can originate in the protected send path.
          if (source != null &&
              localAttaches.any((a) => a.type != MaxAttachType.file)) {
            await _failQueued(localId, chatId);
            continue;
          }
          final resumed = await _resumeUploads(
            owner,
            chatId,
            localId,
            binding,
            route,
            localAttaches,
          );
          if (!resumed) continue;
          final refreshed = await db.attachesForLocal(localId);
          if (refreshed.length != localAttaches.length) {
            await _failQueued(localId, chatId);
            continue;
          }
          localAttaches = refreshed;
        }
        // Never send just a caption or part of an album.
        if (localAttaches.any((a) => !_confirmedAttachment(a))) {
          await _failQueued(localId, chatId);
          continue;
        }
        if (text.trim().isEmpty && localAttaches.isEmpty) {
          await _failQueued(localId, chatId, status: MessageStatus.rejected);
          continue;
        }
        final attachesPayload = localAttaches
            .map((a) => a.toServerPayload())
            .toList(growable: false);
        // Serialize only the final decision and submission with LOGIN/push.
        // Never wait for a network reply on _serial: a push can be that reply.
        late final Future<void> barrier;
        final submit = _serial.then((_) async {
          if (await _resolveSendRoute(chatId) != route ||
              await darkBindingFor(owner, chatId) != binding) {
            return null;
          }
          final cid = await db.pendingOutboxCid(localId, chatId, owner);
          if (cid == null ||
              _stopped ||
              owner != client.myProfileId ||
              client.currentState != MaxConnectionState.connected) {
            return null;
          }
          if (!identical(_serial, barrier)) {
            // A push was queued during the last local reads. Let it commit
            // and take a fresh snapshot before submitting another RPC.
            _drainAgain = true;
            return null;
          }
          final rpc = client.sendMessage(
            chatId: route.chatId,
            peerUserId: route.peerUserId,
            text: text,
            attaches: attachesPayload.isEmpty ? null : attachesPayload,
            replyToId: message.single['reply_to_id'] as int?,
            cid: cid,
          );
          // Attach an error listener immediately, even on a synchronous drop.
          rpc.ignore();
          return (rpc: rpc, cid: cid);
        });
        barrier = submit.then<void>((_) {}, onError: (Object _) {});
        _serial = barrier;
        final sent = await submit;
        if (sent == null) continue;
        if (source == binding && message.single['reply_to_id'] == null) {
          // Already encrypted. Unlocking the chat can proceed during the RPC.
          DarkOutboxPolicy.endDelivery(binding);
          lease = null;
        }
        final cid = sent.cid;
        final res = await sent.rpc;
        final serverId = _serverMsgId(
          res,
          route: route,
          owner: owner,
          cid: cid,
        );
        await _reconcileServerChatId(
          res,
          route,
          chatId,
          owner: owner,
          cid: cid,
        );
        await db.updateMessageByLocalId(
          localId,
          serverId: serverId,
          status: MessageStatus.sent,
          cid: cid,
        );
        if (serverId != null) {
          await db.linkAttachesToServerId(localId, serverId);
          await _mergeMediaAck(chatId, serverId, res);
        }
        await db.removeOutbox(localId);
        _onChat.add(chatId);
      } on MaxRejected catch (e) {
        await _failQueued(
          localId,
          chatId,
          status: e.isPermanent ? MessageStatus.rejected : MessageStatus.failed,
        );
      } catch (e) {
        _log.w('drainOutbox send failed: ${e.runtimeType}');
        if (classifyUploadError(e).transient) {
          if (!await _afterTransportFailure(localId, chatId, owner, attempts)) {
            return;
          }
        } else {
          await _failQueued(localId, chatId);
        }
      } finally {
        if (lease != null) DarkOutboxPolicy.endDelivery(lease);
      }
    }
  }

  /// Редактирование сообщения (opcode 67). Возвращает свежий [MaxMessage]
  /// из локальной БД после успешной правки или null, если сообщения нет
  /// в локальной таблице.
  Future<MaxMessage?> editMessage(
    int chatId,
    int messageId,
    String newText,
  ) async {
    final existing = await db.messageById(messageId);
    if (existing == null || existing.chatId != chatId) {
      _log.w('editMessage: message $messageId not found locally');
      return null;
    }
    try {
      await client.editMessage(
        await _confirmedChatId(chatId),
        messageId,
        newText,
      );
    } catch (e) {
      _log.w('editMessage failed: $e');
      rethrow;
    }
    final editedAt = DateTime.now().millisecondsSinceEpoch;
    await db.updateMessageEdit(messageId, newText, editedAt);
    _onChat.add(chatId);
    return db.messageById(messageId);
  }

  /// Запросить расшифровку у сервера (opcode 202) и закешировать. Если
  /// transcription уже есть — возвращается без обращения к сети.
  Future<String?> transcribeAttach(
    MaxAttach a, {
    required int chatId,
    required int messageId,
  }) async {
    final cached = a.transcription;
    if (cached != null && cached.isNotEmpty) return cached;
    final fileId = a.fileId;
    if (fileId == null) return null;
    final Map<String, dynamic> res;
    try {
      res = await client.transcribeMedia(
        mediaId: fileId,
        chatId: await _confirmedChatId(chatId),
        messageId: messageId,
      );
    } catch (e) {
      _log.w('transcribeMedia failed: $e');
      return null;
    }
    String? text = res['text']?.toString();
    text ??= res['transcription']?.toString();
    if (text == null) {
      final result = res['result'];
      if (result is Map) {
        text = result['text']?.toString();
      }
    }
    if (text == null || text.isEmpty) return null;
    final rowId = a.rowId;
    if (rowId != null) {
      await db.setAttachTranscription(rowId, text);
      _onChat.add(chatId);
    }
    return text;
  }

  Future<void> _forgetTemporaryPath(int rowId, String path) async {
    try {
      await db.raw.update(
        'attachments',
        {'local_path': null},
        where: 'rowid_pk=? AND local_path=? AND status=?',
        whereArgs: [rowId, path, MaxAttachStatus.uploaded.name],
      );
    } catch (e) {
      // Ошибка очистки кэша не отменяет уже принятый сервером файл.
      _log.w('Temporary media reference cleanup: ${e.runtimeType}');
    }
  }

  static final _voiceName = RegExp(
    r'^voice-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.aac$',
  );
  static final _pasteName = RegExp(
    r'^paste-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.png$',
  );

  bool _recordedVoice(MaxAttach a) =>
      a.type == MaxAttachType.audio &&
      !ResentFileInput.isCopyPath(a.localPath) &&
      a.fileName == 'voice.aac' &&
      a.mimeType == 'audio/aac' &&
      a.durationMs != null;

  /// Only known app-owned temporary inputs may be deleted.
  /// A photo selected from the gallery is never a disposable copy.
  Future<File?> _temporaryRetryFile(MaxAttach a) async {
    if (_recordedVoice(a)) return _recordingFile(a);
    final path = a.localPath;
    if (path != null && ResentFileInput.isCopyPath(path)) {
      final file = File(path);
      if (p.basename(path) != a.fileName ||
          !await ResentFileInput.owns(file, await _voiceCache())) {
        throw const RetryFileMissing();
      }
      return file;
    }
    if (a.type != MaxAttachType.photo ||
        path == null ||
        a.mimeType != 'image/png' ||
        a.fileName != 'image.png' ||
        !_pasteName.hasMatch(p.basename(path)) ||
        p.dirname(path) != (await _voiceCache()).path) {
      return null;
    }
    return File(path);
  }

  Future<void> _releaseTemporaryFile(int rowId, File file) async {
    await _forgetTemporaryPath(rowId, file.path);
    try {
      if (ResentFileInput.isCopyPath(file.path)) {
        await ResentFileInput.remove(file, await _voiceCache());
      } else {
        await file.delete();
      }
    } on FileSystemException {
      _log.w('Temporary media cleanup failed');
    }
  }

  Future<File> _recordingFile(MaxAttach a) async {
    final path = a.localPath;
    final cache = await _voiceCache();
    // Никогда не загружать и не удалять выбранные пользователем файлы,
    // ссылки или произвольные пути из старых записей базы.
    if (path == null ||
        p.dirname(path) != cache.path ||
        !_voiceName.hasMatch(p.basename(path)) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const VoiceRecordingMissing();
    }
    final file = File(path);
    final size = await _safeSize(path);
    if (size == null || size <= 0 || size > 8 * 1024 * 1024 || size != a.size) {
      throw const VoiceRecordingMissing();
    }
    return file;
  }

  /// Выполняется только по нажатию «Повторить», под блокировкой политики.
  /// Пока файл не принят, не создаём outbox и не меняем исходный cid.
  Future<bool> _retryVoiceUpload(
    int owner,
    int chatId,
    String localId,
    String binding,
    bool confirmHeld,
    MaxAttach a,
  ) async {
    final rowId = a.rowId;
    if (rowId == null ||
        !_recordedVoice(a) ||
        a.status != MaxAttachStatus.failed) {
      return false;
    }
    final state = confirmHeld ? MessageStatus.held : MessageStatus.failed;
    final rows = await db.raw.rawQuery(
      '''
      SELECT m.rowid_pk FROM messages m JOIN attachments a
        ON m.local_id=a.message_local_id AND m.chat_id=a.chat_id
      WHERE m.local_id=? AND m.chat_id=? AND m.sender_id=? AND m.id IS NULL
        AND m.direction=? AND m.status=? AND m.dm_binding IS NULL
        AND a.rowid_pk=? AND a.message_server_id IS NULL AND a.status=?
      LIMIT 2
      ''',
      [
        localId,
        chatId,
        owner,
        MessageDirection.outgoing.name,
        state.name,
        rowId,
        MaxAttachStatus.failed.name,
      ],
    );
    if (rows.length != 1) return false;
    final file = await _recordingFile(a);
    Future<bool> upload(File source) async {
      await _resolveSendRoute(chatId);
      if (await darkBindingFor(owner, chatId) != binding ||
          await storage.readMyUserId() != owner ||
          _stopped ||
          client.myProfileId != owner ||
          client.currentState != MaxConnectionState.connected) {
        return false;
      }
      await uploader.upload(_retryInput(a, source), rowId);
      return true;
    }

    try {
      // Existing recordings predate fingerprints and require explicit retry.
      final digest = a.retryDigest;
      final done =
          digest == null
              ? await upload(file)
              : await withVerifiedRetryFile(file.path, a.size!, digest, upload);
      if (!done) return false;
    } on RetryFileMissing {
      throw const VoiceRecordingMissing();
    } catch (e) {
      _log.w('Voice retry failed: ${e.runtimeType}');
      if (!await file.exists()) throw const VoiceRecordingMissing();
      return false;
    }
    await _releaseTemporaryFile(rowId, file);
    return await storage.readMyUserId() == owner &&
        await darkBindingFor(owner, chatId) == binding &&
        !_stopped &&
        client.myProfileId == owner;
  }

  Future<bool> retryFailed(
    int chatId,
    String localId, {
    bool confirmHeld = false,
  }) async {
    final owner = client.myProfileId;
    if (_stopped || owner == null || owner <= 0 || !_retrying.add(localId)) {
      return false;
    }
    String? lease;
    try {
      final binding = await darkBindingFor(owner, chatId);
      if (binding == null || !DarkOutboxPolicy.beginDelivery(binding)) {
        return false;
      }
      lease = binding;
      if (await storage.readMyUserId() != owner ||
          await storage.darkRequired(binding) ||
          await darkBindingFor(owner, chatId) != binding ||
          _stopped ||
          client.myProfileId != owner) {
        return false;
      }
      final files = await db.attachesForLocal(localId);
      final incomplete = files.where(
        (a) => a.status != MaxAttachStatus.uploaded,
      );
      if (files.length == 1 &&
          _recordedVoice(files.single) &&
          files.single.status == MaxAttachStatus.failed) {
        if (!await _retryVoiceUpload(
          owner,
          chatId,
          localId,
          binding,
          confirmHeld,
          files.single,
        )) {
          return false;
        }
      } else if (!incomplete.every(_canResumeUpload)) {
        throw const RetryFileMissing();
      }
      final changed = await db.retryUnconfirmed(
        owner: owner,
        chatId: chatId,
        localId: localId,
        binding: binding,
        confirmHeld: confirmHeld,
      );
      if (!changed) return false;
      _onChat.add(chatId);
      _requestDrain();
      return true;
    } on RetryFileMissing {
      rethrow;
    } on VoiceRecordingMissing {
      rethrow;
    } catch (_) {
      return false;
    } finally {
      _retrying.remove(localId);
      if (lease != null) DarkOutboxPolicy.endDelivery(lease);
    }
  }

  /// Отправить статус «печатает». При оборванном сокете молча проглатывает.
  Future<void> sendTyping(int chatId, {bool active = true}) async {
    try {
      final serverId = await _confirmedChatId(chatId);
      if (serverId != 0) await client.typing(serverId, isTyping: active);
    } catch (e) {
      _log.d('typing swallowed: $e');
    }
  }

  Future<void> _serial = Future.value();
  bool _stopped = false;

  /// A login contains a page, not the entire account. Only an explicit
  /// server status can hide a row that is outside that page.
  Future<void> _onSyncedChats(
    List<dynamic> chats, {
    Object? expectedSession,
    Map<int, int>? ownPreviews,
  }) {
    bool valid() =>
        !_stopped &&
        (expectedSession == null ||
            identical(expectedSession, client.callSession));
    _serial = _serial
        .then((_) async {
          if (!valid()) return;
          final owner = client.myProfileId;
          if (owner == null ||
              owner <= 0 ||
              await storage.readMyUserId() != owner) {
            return;
          }
          if (!valid() || owner != client.myProfileId) return;
          final byId = <int, Map>{};
          final self = chats.whereType<Map>().where((row) => row['id'] == 0);
          if (self.isNotEmpty) {
            _savedOwner = null;
            if (self.length == 1 && _savedRecord(self.single, owner)) {
              byId[0] = self.single;
            } else if (self.any((row) => row['id'] is int && _hidden(row)) &&
                await db.chatByServerId(0) != null) {
              await db.hideServerChat(0);
            }
          }
          for (final raw in chats.whereType<Map>()) {
            final id = raw['id'];
            if (id is! int || id == 0) continue;
            if (!byId.containsKey(id) || !_hidden(byId[id]!)) byId[id] = raw;
          }
          final names = <int, int>{};
          final media = <Map>[];
          for (final entry in byId.entries) {
            if (!valid() || owner != client.myProfileId) return;
            try {
              final cm = entry.value;
              final id = entry.key;
              if (_hidden(cm)) {
                await db.hideServerChat(id);
                continue;
              }
              final row = await _mergeChat(id, cm, owner);
              if (row == null || row.isHidden) continue;
              if (row.isSaved) {
                _savedOwner = owner;
              } else if (row.peerUserId != null && !row.nameLocked) {
                names[row.id] = row.peerUserId!;
              }
              final lm = cm['lastMessage'];
              if (lm is Map &&
                  !_hidden(lm) &&
                  lm['deleted'] != true &&
                  lm['removed'] != true) {
                media.add(cm);
                // A manual refresh may be the only notice of a send from
                // another MAX client. A preview, even with a cid, can be
                // truncated. Only use its ID to check for a missing row.
                if (ownPreviews != null &&
                    row.isDialog &&
                    lm['sender'] == owner &&
                    lm['sender'] is int &&
                    lm['time'] is int &&
                    lm['time'] == row.lastMessageTimeMs &&
                    (lm['chatId'] == null || lm['chatId'] == id)) {
                  final mid = maxWireInt(lm['id']);
                  if (mid != null && mid != 0 && (id != 0 || lm['id'] is int)) {
                    ownPreviews[row.id] = mid;
                  }
                }
              }
            } catch (e) {
              _log.w('Chat update skipped: ${e.runtimeType}');
            }
          }
          if (!valid() || owner != client.myProfileId) return;
          _onChat.add(0);
          if (names.isNotEmpty) unawaited(_resolvePeerNames(names));
          await _ingestSyncedChats(media);
        })
        .catchError((Object e) {
          _log.w('Chat update failed: ${e.runtimeType}');
        });
    return _serial;
  }

  Future<void> refreshChats() async {
    if (_stopped || client.currentState != MaxConnectionState.connected) {
      throw MaxNotConnected(uiText("Нет соединения"));
    }
    final session = client.callSession;
    final owner = client.myProfileId;
    bool current() =>
        !_stopped &&
        owner == client.myProfileId &&
        identical(session, client.callSession);
    // No local IDs exist on a new device if LOGIN returned no rows and
    // the first list request failed. Pull-to-refresh must retry that page.
    if (_chatPages.retry && canLoadMoreChats) {
      await loadMoreChats();
      unawaited(restoreLoginHistory());
    }
    final ids =
        (await db.chats(includeArchived: true))
            .map((c) => c.serverChatId)
            .whereType<int>()
            .where(
              (id) =>
                  id != 0 ||
                  _savedOwner != null && _savedOwner == client.myProfileId,
            )
            .toSet()
            .toList();
    // Only repair a few recent dialogs on pull-to-refresh. Opening a chat
    // and regular login restoration cover the rest without a request burst.
    var repairsLeft = 3;
    for (var offset = 0; offset < ids.length; offset += 40) {
      if (!current()) return;
      final batch = ids.skip(offset).take(40).toList();
      final response = await client.chatInfo(batch);
      if (!current()) return;
      final rows = response['chats'] ?? response['items'] ?? response['result'];
      if (rows is List && response['error'] == null) {
        final ownPreviews = <int, int>{};
        await _onSyncedChats(
          rows
              .whereType<Map>()
              .where((row) => batch.contains(row['id']))
              .toList(),
          expectedSession: session,
          ownPreviews: repairsLeft > 0 ? ownPreviews : null,
        );
        // Run outside _serial so a concurrent push or outbox echo can
        // complete. An older in-flight page need not include the new ID.
        for (final entry in ownPreviews.entries) {
          if (repairsLeft == 0) break;
          if (!current()) return;
          final id = entry.key;
          final active = _inFlightHistory[id];
          if (active != null) await active;
          if (!current()) return;
          if (await db.messageById(entry.value) != null ||
              _historyRevision.containsKey(id) ||
              !current()) {
            continue;
          }
          repairsLeft--;
          await syncHistory(id);
        }
      }
    }
  }

  static bool _hidden(Map row) =>
      const {
        'HIDDEN',
        'REMOVED',
        'DELETED',
        'LEFT',
        'KICKED',
        'CLOSED_BY_USER',
        'CLOSED',
      }.contains(row['status']?.toString().toUpperCase()) ||
      row['hidden'] == true ||
      row['removed'] == true ||
      row['deleted'] == true;

  Future<MaxChat?> _mergeChat(int id, Map cm, int owner) async {
    MaxChat? existing = await db.chatByServerId(id);
    final type = (cm['type'] ?? cm['chatType'])?.toString().toUpperCase();
    final participants = cm['participants'];
    // Two members do not prove a conversation is a personal chat.
    if (type == null && existing == null) return null;
    final direct =
        type == 'DIALOG' || (type == null && existing?.isDialog == true);
    final group =
        type != null ? type != 'DIALOG' : (existing?.isGroup ?? false);
    final saved = id == 0;
    if (saved &&
        (!_savedRecord(cm, owner) ||
            existing != null &&
                (!existing.isSaved || existing.peerUserId != owner))) {
      return null;
    }
    int? peer = saved ? owner : null;
    if (!saved &&
        direct &&
        !group &&
        participants is Map &&
        participants.isNotEmpty) {
      final ids =
          participants.keys.map((k) => int.tryParse(k.toString())).toSet();
      if (ids.length == 2 && ids.contains(owner) && !ids.contains(null)) {
        peer = ids.firstWhere((v) => v != owner);
        if (peer == null || peer <= 0) return null;
      } else if (ids.length >= 2 ||
          (ids.length == 1 && !ids.contains(owner) && existing == null)) {
        // A partial/ambiguous participant list must never select another user.
        if (existing != null && ids.length >= 2) await db.hideServerChat(id);
        return null;
      }
    }
    if (direct && peer == null && existing?.peerUserId == null) return null;
    if (existing != null &&
        (group && existing.isDialog ||
            direct && existing.isGroup ||
            peer != null &&
                existing.peerUserId != null &&
                peer != existing.peerUserId)) {
      await db.hideServerChat(id);
      return null;
    }
    if (!saved && existing == null && peer != null) {
      final local =
          (await db.dialogsForPeer(
            peer,
          )).where((c) => c.serverChatId == null).toList();
      if (local.length == 1) existing = local.single;
    }
    if (!saved && existing == null) {
      final provisional = await db.chat(id);
      if (provisional != null &&
          provisional.serverChatId == null &&
          provisional.peerUserId == null) {
        existing = provisional;
      }
    }
    // Local id 0 is reserved for invalidating the chat list.
    final localId =
        existing?.id ?? await db.freeLocalId(saved ? -0x4000000000000000 : id);
    final row = existing ?? MaxChat(id: localId);
    final last = cm['lastMessage'];
    final removed = last is Map && _hidden(last);
    final time = (last is Map ? last['time'] : null) ?? cm['lastEventTime'];
    final stamp =
        time is int && time > 0 && time < 8640000000000000 ? time : null;
    final fresh = stamp != null && stamp >= (row.lastMessageTimeMs ?? 0);
    final count = cm['newMessages'];
    String? preview;
    if (fresh && last is Map && !removed) {
      final files = last['attaches'] ?? last['attachments'];
      // Equal timestamps are intentional: repair old generic placeholders
      // when a LOGIN snapshot repeats the last event after an upgrade.
      final caption = chatPreview(last['text'], files);
      preview = caption.isNotEmpty ? caption : forwardCaption(last);
    }
    final rawTitle = cm['title'] ?? cm['name'];
    String? title;
    if (!row.nameLocked &&
        rawTitle is String &&
        rawTitle.trim().isNotEmpty &&
        (group || row.title == null)) {
      title = rawTitle.trim();
    }
    final updated = row.copyWith(
      title: saved ? 'Избранное' : title,
      isGroup: group,
      isChannel: type == null ? row.isChannel : type == 'CHANNEL',
      avatarUrl: saved ? null : displayAvatarUrl(cm),
      peerUserId: peer,
      serverChatId: id,
      isHidden:
          row.isHidden && cm['status']?.toString().toUpperCase() != 'ACTIVE',
      unreadCount:
          count is int && count >= 0 && (stamp == null || fresh) ? count : null,
      lastMessageTimeMs: fresh ? stamp : null,
      lastMessagePreview: removed && (stamp == null || fresh) ? '' : preview,
    );
    await db.upsertChat(updated);
    return updated;
  }

  /// Один op32 CONTACT_INFO на всех собеседников диалогов без имени → title.
  Future<void> _resolvePeerNames(Map<int, int> dialogPeers) async {
    final peerIds = dialogPeers.values.toSet();
    try {
      final info = await client.contactInfo(peerIds.toList());
      final names = <int, String>{};
      final portraits = <int, String>{};
      final removed = <int>{};
      final arr = info['contacts'] ?? info['items'] ?? info['contactList'];
      if (arr is List) {
        for (final e in arr) {
          if (e is! Map) continue;
          final profile = e['contact'] ?? e;
          if (profile is! Map) continue;
          final uid = profile['id'];
          if (uid is! int || !peerIds.contains(uid)) continue;
          final mm = profile.map((k, v) => MapEntry(k.toString(), v));
          final name = displayContactName(mm);
          final image = displayAvatarUrl(mm);
          if (isAvatarRemoved(mm)) removed.add(uid);
          if (image != null) portraits[uid] = image;
          if (name != null && name.isNotEmpty) {
            names[uid] = name;
          }
        }
      }
      var changed = false;
      for (final entry in dialogPeers.entries) {
        final name = names[entry.value];
        final portrait = portraits[entry.value];
        final clear = removed.contains(entry.value) && portrait == null;
        if (name == null && portrait == null && !clear) continue;
        final c = await db.chat(entry.key);
        if (_stopped ||
            c == null ||
            c.isHidden ||
            c.isGroup ||
            c.peerUserId != entry.value) {
          continue;
        }
        if (clear) {
          await db.clearContactAvatar(entry.value);
          changed = true;
        }
        final update = <String, Object?>{
          if (name != null && !c.nameLocked && name != c.title) 'title': name,
          if (portrait != null && portrait != c.avatarUrl)
            'avatar_url': portrait,
        };
        if (update.isEmpty) continue;
        await db.raw.update(
          'chats',
          update,
          where:
              'id=? AND peer_user_id=? AND is_hidden=0${update.containsKey('title') ? ' AND name_locked=0' : ''}',
          whereArgs: [entry.key, entry.value],
        );
        changed = true;
      }
      _log.i(
        'DIAG resolvePeerNames: запрошено ${peerIds.length}, имён '
        '${names.length}',
      );
      if (changed) _onChat.add(0);
    } catch (e) {
      _log.w('resolvePeerNames (op32) failed: ${e.runtimeType}');
    }
  }

  Future<void> _ingestSyncedChats(List<dynamic> chats) async {
    final myId = await storage.readMyUserId();
    for (final raw in chats) {
      if (_stopped || myId == null || myId != client.myProfileId) return;
      if (raw is! Map) continue;
      final cm = raw.map((k, v) => MapEntry(k.toString(), v));
      final serverChatId = cm['id'];
      final lm = cm['lastMessage'];
      if (serverChatId is! int || lm is! Map) continue;
      final m = lm.map((k, v) => MapEntry(k.toString(), v));
      final msgId = maxWireInt(m['id']);
      if (msgId == null ||
          msgId == 0 ||
          (serverChatId == 0 && m['id'] is! int) ||
          (m['chatId'] != null && m['chatId'] != serverChatId)) {
        continue;
      }
      final cid = m['cid'];
      if (m['sender'] is int && m['sender'] == myId && cid is int) {
        final chat = await db.chatByServerId(serverChatId);
        if (chat != null &&
            !chat.isHidden &&
            await db.linkEchoByCid(
              chatId: chat.id,
              owner: myId,
              cid: cid,
              serverId: msgId,
            )) {
          await _mergeMediaLinks(
            chat.id,
            msgId,
            m['attaches'] ?? m['attachments'],
          );
          _onChat.add(chat.id);
        }
        continue;
      }
      final attRaw = m['attaches'] ?? m['attachments'];
      if (attRaw is! List ||
          m['sender'] is! int ||
          (m['time'] != null && m['time'] is! int)) {
        continue;
      }
      // Только НАСТОЯЩЕЕ медиа (фото/видео/аудио/файл). Системные вложения
      // (_type: CONTROL — приветствие «Избранного», сервисные события) НЕ тянем,
      // иначе в списке всплывают служебные чаты вроде «welcome.saved.dialog».
      final media = attRaw.where(isDisplayMedia).toList();
      if (media.isEmpty) continue;
      if (await db.isProcessed(msgId)) continue; // уже есть (push/прошлый синк)
      final sender = (m['sender'] as num?)?.toInt();
      // Своё отправленное эхо пропускаем — оно линкуется по cid отдельно.
      if (sender == myId) continue;
      final localChatId = await db.localChatIdForServer(serverChatId);
      final text = m['text'] is String ? m['text'] as String : '';
      final time =
          (m['time'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
      await db.insertMessage(
        MaxMessage(
          id: msgId,
          chatId: localChatId,
          senderId: sender,
          text: text,
          timeMs: time,
          direction: MessageDirection.incoming,
        ),
      );
      await _persistAttaches(
        media,
        chatId: localChatId,
        sender: sender,
        messageServerId: msgId,
      );
      // The chat snapshot already contains the correct unread count.
      await db.markProcessed(msgId);
      _onChat.add(localChatId);
      _log.i('синк: восстановлено входящее медиа msg=$msgId chat=$localChatId');
    }
  }

  int? _previewAtReceipt() {
    if (_stopped || onDesktopMessage == null) return null;
    try {
      final owner = client.myProfileId;
      if (owner != null && wantsDesktopPreview?.call(owner) == true) {
        return DarkOutboxPolicy.previewRevision;
      }
    } catch (_) {
      // A profile switch must never interrupt the message stream.
    }
    return null;
  }

  Future<void> _onPush(IncomingMessage m, int? previewRevision) async {
    if (_stopped) return;
    final myId = await storage.readMyUserId();
    if (myId == null || myId <= 0 || client.myProfileId != myId || _stopped) {
      return;
    }
    final known = await db.chatByServerId(m.chatId);
    if (m.chatId == 0 &&
        (known == null ||
            !known.isSaved ||
            known.peerUserId != myId ||
            _savedOwner != myId ||
            m.sender != myId ||
            m.messageId == null ||
            m.messageId == 0)) {
      return;
    }
    if (known?.isHidden == true) return;
    if (known?.peerUserId != null &&
        m.sender != myId &&
        m.sender != known!.peerUserId) {
      return;
    }
    if (m.messageId != null && await db.isProcessed(m.messageId!)) return;

    // A service push alone cannot establish a peer or a conversation.
    // Wait for the server's chat snapshot before displaying unknown contacts.
    if (known == null && isServiceOnly(m.text, m.attaches)) return;
    final joined = isContactJoinedNotice(m.text, m.attaches);
    final preview = chatPreview(m.text, m.attaches);
    if (preview.isEmpty) return;

    final dir =
        (m.sender == myId)
            ? MessageDirection.outgoing
            : MessageDirection.incoming;

    // Входящий несёт СЕРВЕРНЫЙ chatId; пишем под локальной строкой диалога,
    // если она известна (диалог открывали из контакта по userId).
    final localChatId = await db.localChatIdForServer(m.chatId);

    // Эхо собственного отправленного: слинковать с локальной строкой по cid,
    // не вставляя дубль.
    if (dir == MessageDirection.outgoing &&
        m.cid != null &&
        m.messageId != null) {
      final linked = await db.linkEchoByCid(
        chatId: localChatId,
        owner: myId,
        cid: m.cid!,
        serverId: m.messageId!,
      );
      if (linked) {
        await _mergeMediaLinks(localChatId, m.messageId, m.attaches);
        await db.markProcessed(m.messageId!);
        _onChat.add(localChatId);
        return;
      }
    }

    final msg = MaxMessage(
      id: m.messageId,
      chatId: localChatId,
      senderId: m.sender,
      text:
          m.text.trim().isEmpty && !m.attaches.any(isDisplayMedia)
              ? preview
              : m.text,
      timeMs: m.timeMs ?? DateTime.now().millisecondsSinceEpoch,
      direction: dir,
    );
    await _storeReceived(msg);
    if (m.attaches.isNotEmpty && m.messageId != null) {
      await _persistAttaches(
        m.attaches,
        chatId: localChatId,
        sender: m.sender,
        messageServerId: m.messageId,
      );
    }
    await db.updateChatPreview(
      chatId: localChatId,
      timeMs: msg.timeMs,
      preview: preview,
      incUnread: !joined && dir == MessageDirection.incoming ? 1 : 0,
    );
    if (m.messageId != null) await db.markProcessed(m.messageId!);
    _onChat.add(localChatId);
    final alert = onNewMessage;
    if (!_stopped &&
        !joined &&
        client.myProfileId == myId &&
        (alert != null || onDesktopMessage != null) &&
        dir == MessageDirection.incoming &&
        m.sender != null &&
        m.messageId != null &&
        known?.isMuted != true &&
        known?.isArchived != true &&
        (known?.lastMessageTimeMs ?? 0) <= msg.timeMs) {
      // No account identifiers, sender, preview or text pass to Android.
      if (alert != null) {
        unawaited(Future<void>.sync(alert).catchError((Object _) {}));
      }
      if (onDesktopMessage != null &&
          known != null &&
          known.id == localChatId) {
        unawaited(
          _desktopAlert(
            myId,
            known,
            m,
            previewRevision,
          ).catchError((Object _) {}),
        );
      }
    }
  }

  Future<void> _desktopAlert(
    int owner,
    MaxChat chat,
    IncomingMessage message,
    int? revision,
  ) async {
    bool active() => !_stopped && client.myProfileId == owner;
    bool canShow() =>
        active() &&
        revision != null &&
        revision == DarkOutboxPolicy.previewRevision &&
        wantsDesktopPreview?.call(owner) == true;
    String? snippet;
    if (canShow() &&
        message.attaches.isEmpty &&
        message.text.isNotEmpty &&
        message.text.length <= 8192 &&
        message.text.trim() != protectedForwardLabel &&
        !isDarkText(message.text)) {
      try {
        final binding = await darkBindingFor(owner, chat.id);
        if (binding != null &&
            !await storage.darkRequired(binding) &&
            binding == await darkBindingFor(owner, chat.id)) {
          final plain =
              message.text
                  .replaceAll(
                    RegExp(
                      r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\s]+',
                    ),
                    ' ',
                  )
                  .trim();
          // Leave possible one-time codes and opaque payloads out of banners.
          if (plain.isNotEmpty &&
              !RegExp(
                r'\d(?:[- ]?\d){3}|[A-Za-z0-9+/_-]{48}',
              ).hasMatch(plain)) {
            snippet = String.fromCharCodes(plain.runes.take(120));
          }
        }
      } catch (_) {
        // Keep a generic alert if the protected store is unavailable.
      }
    }
    if (!active()) return;
    final latest = await db.chat(chat.id);
    if (!active() ||
        latest == null ||
        latest.isMuted ||
        latest.isHidden ||
        latest.isArchived ||
        latest.isSaved ||
        latest.peerUserId != chat.peerUserId ||
        latest.isGroup != chat.isGroup ||
        latest.isChannel != chat.isChannel ||
        latest.serverChatId != message.chatId) {
      return;
    }
    await onDesktopMessage!(owner, canShow() ? snippet : null);
  }
}
