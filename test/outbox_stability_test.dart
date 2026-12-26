import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? get lastSyncedChats => null;
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  final changes = StreamController<MaxConnectionState>.broadcast(sync: true);
  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();
  @override
  Stream<MaxConnectionState> get connectionState => changes.stream;

  final requests = <({int? cid, int? reply, String text})>[];
  final started = Completer<void>();
  final first = Completer<Map<String, dynamic>>();
  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    requests.add((cid: cid, reply: replyToId, text: text));
    if (requests.length == 1) {
      started.complete();
      return first.future;
    }
    return {
      'message': {'id': 500 + requests.length},
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late AppDatabase db;
  late _Client client;
  late MessagesRepository repo;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
    client = _Client();
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
    await repo.start();
    client.currentState = MaxConnectionState.connected;
  });
  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await client.pushes.close();
    await client.changes.close();
    await db.close();
  });

  Future<void> queue(int id) async {
    final text = 'text$id';
    final local = 'local$id';
    await db.insertMessage(
      MaxMessage(
        chatId: 15,
        senderId: 7,
        text: text,
        timeMs: id,
        direction: MessageDirection.outgoing,
        status: MessageStatus.pending,
        localId: local,
        replyToId: 44,
      ),
      cid: id,
    );
    await db.enqueueOutbox(localId: local, chatId: 15, text: text);
    await db.raw.update(
      'outbox',
      {'created_at': id},
      where: 'local_id=?',
      whereArgs: [local],
    );
  }

  Future<void> echo() async {
    final event = repo.changedChats.firstWhere((id) => id == 15);
    client.pushes.add(
      IncomingMessage(
        chatId: 51,
        sender: 7,
        messageId: 501,
        text: client.requests.first.text,
        cid: client.requests.first.cid,
        raw: Uint8List(0),
      ),
    );
    await event.timeout(const Duration(seconds: 3));
  }

  test(
    'A new connection during drain retries once with the original cid and reply',
    () async {
      await queue(1);
      final drain = repo.drainOutbox();
      await client.started.future;
      client.changes.add(MaxConnectionState.connected);
      client.changes.add(MaxConnectionState.connected);
      final joined = repo.drainOutbox();
      client.first.completeError(const MaxNotConnected('old socket'));
      await Future.wait([drain, joined]);
      expect(
        client.requests,
        List.filled(2, (cid: 1, reply: 44, text: 'text1')),
      );
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(15)).single.id, 502);
    },
  );

  test(
    'A reconnect before a failed send enters the queue still flushes it',
    () async {
      final send = repo.sendText(15, 'reply', replyToId: 44);
      await client.started.future;
      client.changes.add(MaxConnectionState.connected);
      await repo.drainOutbox();
      final sent = repo.changedChats.where((id) => id == 15).take(2).toList();
      client.first.completeError(const MaxNotConnected('old socket'));
      await send;
      await sent.timeout(const Duration(seconds: 3));
      expect(client.requests, hasLength(2));
      expect(client.requests.first.reply, 44);
      expect(client.requests.last, client.requests.first);
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  test(
    'A late reject cannot demote a confirmed send or lose its attachments',
    () async {
      await queue(1);
      await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.file,
          status: MaxAttachStatus.uploaded,
          token: 'fixture',
        ),
        chatId: 15,
        messageLocalId: 'local1',
      );
      final drain = repo.drainOutbox();
      await client.started.future;
      await echo();
      client.first.completeError(
        const MaxRejected('stale', 3, reason: 'chat.not.found'),
      );
      await drain;
      final confirmed = (await db.messages(15)).single;
      expect(confirmed.id, 501);
      expect(confirmed.status, MessageStatus.sent);
      expect(await db.attachesForServer(501), hasLength(1));
      expect(await db.dequeueOutbox(), isEmpty);
      expect(client.requests, hasLength(1));
    },
  );

  test('A confirmed text survives a late negative RPC response', () async {
    final send = repo.sendText(15, 'text');
    await client.started.future;
    await echo();
    client.first.completeError(
      const MaxRejected('stale', 3, reason: 'chat.not.found'),
    );
    final sent = await send;
    expect(sent.id, 501);
    expect(sent.status, MessageStatus.sent);
    expect((await db.messages(15)).single.status, MessageStatus.sent);
  });

  test('Echo before timeout allows the next queued text to proceed', () async {
    await queue(1);
    await queue(2);
    final drain = repo.drainOutbox();
    await client.started.future;
    await echo();
    client.first.completeError(const MaxTimeout('stale timeout'));
    await drain;
    expect(client.requests.map((r) => r.cid), [1, 2]);
    expect(await db.dequeueOutbox(), isEmpty);
  });

  test(
    'An incomplete album cannot turn into a caption or a partial upload',
    () async {
      await queue(1);
      await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.photo,
          status: MaxAttachStatus.uploaded,
          token: 'fixture',
        ),
        chatId: 15,
        messageLocalId: 'local1',
      );
      await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.photo,
          status: MaxAttachStatus.failed,
        ),
        chatId: 15,
        messageLocalId: 'local1',
      );
      client.first.complete({
        'message': {'id': 502},
      });
      await repo.drainOutbox();
      expect(client.requests, isEmpty);
      expect((await db.messages(15)).single.status, MessageStatus.failed);
      expect(await db.attachesForLocal('local1'), hasLength(2));
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );
}
