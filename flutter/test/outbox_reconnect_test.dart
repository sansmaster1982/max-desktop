import 'dart:async';
import 'dart:io';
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
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Storage extends SecureStorage {
  int checks = 0;
  int pushAt = 2;
  void Function()? afterRoute;

  @override
  Future<String> darkBinding(
    int owner,
    int chatId,
    bool group,
    int? peer, {
    Iterable<int> aliases = const [],
  }) async {
    final key = await super.darkBinding(
      owner,
      chatId,
      group,
      peer,
      aliases: aliases,
    );
    if (++checks == pushAt) afterRoute?.call();
    return key;
  }
}

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? get lastSyncedChats => null;
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  final sync = StreamController<List<dynamic>>.broadcast(sync: true);
  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => sync.stream;
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();

  final requests = <({int? chatId, int? cid})>[];
  final firstRequest = Completer<void>();
  final secondRequest = Completer<void>();
  Completer<void>? hold;
  bool acknowledge = false;

  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    requests.add((chatId: chatId, cid: cid));
    if (!firstRequest.isCompleted) firstRequest.complete();
    if (requests.length == 2) secondRequest.complete();
    await hold?.future;
    if (!acknowledge) throw const MaxTimeout('lost response');
    return {
      'message': {'id': 555},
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
  late _Storage storage;
  late int alerts;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    storage = _Storage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
    await db.upsertChat(const MaxChat(id: 22, serverChatId: 15, isGroup: true));
    client = _Client();
    alerts = 0;
    repo = MessagesRepository(
      onNewMessage: () async {
        alerts++;
      },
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
    await client.sync.close();
    await db.close();
  });

  Future<void> push(int chatId, int localChat, int sender, int serverId) async {
    final updated = repo.changedChats.firstWhere((id) => id == localChat);
    client.pushes.add(
      IncomingMessage(
        chatId: chatId,
        sender: sender,
        messageId: serverId,
        text: 'test',
        cid: client.requests.firstOrNull?.cid,
        raw: Uint8List(0),
      ),
    );
    await updated.timeout(const Duration(seconds: 3));
  }

  test(
    'Local alerts only for new incoming, visible, unmuted messages',
    () async {
      await push(51, 15, 8, 401);
      expect(alerts, 1);
      client.pushes.add(
        IncomingMessage(
          chatId: 51,
          messageId: 401,
          sender: 8,
          text: 'duplicate',
          raw: Uint8List(0),
        ),
      );
      await push(51, 15, 7, 402);
      expect(alerts, 1);
      await db.setChatFlag(15, muted: true);
      await push(51, 15, 8, 403);
      await db.setChatFlag(15, muted: false, archived: true);
      await push(51, 15, 8, 404);
      expect(alerts, 1);
      await db.setChatFlag(15, archived: false);
      await push(51, 15, 8, 405);
      expect(alerts, 2);
      expect((await db.messages(15)), hasLength(5));
    },
  );

  test(
    'A confirmed upload with both keys is displayed once per attachment',
    () async {
      final pending = await repo.sendText(15, 'test');
      for (final id in [14, 33]) {
        await db.insertAttach(
          MaxAttach(type: MaxAttachType.file, fileId: id),
          chatId: 15,
          messageLocalId: pending.localId,
        );
      }
      await push(51, 15, 7, 555);
      await db.insertAttach(
        const MaxAttach(type: MaxAttachType.file, fileId: 45),
        chatId: 15,
        messageServerId: 555,
      );
      final sent = (await db.messages(15)).single;
      expect(sent.attaches.map((a) => a.fileId), [14, 33, 45]);
    },
  );

  const group = 'maxim_dm_v1_7_chat_15';
  const vault = FlutterSecureStorage();
  Future<DarkChat> policy([String key = group]) async {
    final chat = DarkChat(
      binding: () async => key,
      holdUnprotected: (key) => repo.holdUnprotected(15, key),
    );
    addTearDown(chat.dispose);
    await chat.ready;
    return chat;
  }

  test(
    'Offline enable and disable persist holds before the first reconnect',
    () async {
      final first = await repo.sendText(15, 'first');
      final second = await repo.sendText(15, 'second');
      final chat = await policy();
      client.currentState = MaxConnectionState.disconnected;
      await chat.configure(chat.revision, 'fixture');
      expect(await db.dequeueOutbox(), isEmpty);
      expect(
        (await db.messages(15)).map((m) => m.status),
        everyElement(MessageStatus.held),
      );
      await chat.configure(chat.revision, null);
      client.currentState = MaxConnectionState.connected;
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests, hasLength(2));
      expect(await repo.retryFailed(15, first.localId!), isFalse);
      expect(
        await repo.retryFailed(22, first.localId!, confirmHeld: true),
        isFalse,
      );
      expect(
        await repo.retryFailed(15, second.localId!, confirmHeld: true),
        isTrue,
      );
      await repo.drainOutbox();
      expect(client.requests, hasLength(3));
      expect(client.requests.last, client.requests[1]);
      final rows = await db.messages(15);
      expect(
        rows.singleWhere((m) => m.localId == first.localId).status,
        MessageStatus.held,
      );
      expect(
        rows.singleWhere((m) => m.localId == second.localId).status,
        MessageStatus.sent,
      );
    },
  );

  test(
    'Tapping a failed bubble leaves other failures and held rows alone',
    () async {
      final held = await repo.sendText(15, 'held');
      final chat = await policy();
      await chat.configure(chat.revision, 'fixture');
      await chat.configure(chat.revision, null);
      for (final local in ['a', 'b']) {
        await db.insertMessage(
          MaxMessage(
            chatId: 15,
            senderId: 7,
            localId: local,
            text: local,
            timeMs: 1,
            direction: MessageDirection.outgoing,
            status: MessageStatus.failed,
          ),
        );
      }
      client.acknowledge = true;
      expect(await repo.retryFailed(15, 'b'), isTrue);
      await repo.drainOutbox();
      final rows = {for (final m in await db.messages(15)) m.localId: m.status};
      expect(rows[held.localId], MessageStatus.held);
      expect(rows['a'], MessageStatus.failed);
      expect(rows['b'], MessageStatus.sent);
      expect(client.requests, hasLength(2));
    },
  );

  test(
    'An interrupted hold transaction prevents enabling protection',
    () async {
      await repo.sendText(15, 'queued');
      final chat = await policy();
      await db.raw.execute("""
      CREATE TRIGGER fail_hold BEFORE DELETE ON outbox
      BEGIN SELECT RAISE(ABORT, 'fixture'); END
    """);
      await expectLater(
        chat.configure(chat.revision, 'fixture'),
        throwsA(isA<DarkChatError>()),
      );
      expect(chat.enabled, isFalse);
      expect(await vault.read(key: group), isNull);
      expect((await db.messages(15)).single.status, MessageStatus.pending);
      expect(await db.dequeueOutbox(), hasLength(1));
      await db.raw.execute('DROP TRIGGER fail_hold');
      await chat.configure(chat.revision, 'fixture');
      expect((await db.messages(15)).single.status, MessageStatus.held);
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  test('A delayed echo confirms a held row without another attempt', () async {
    await repo.sendText(15, 'test');
    final chat = await policy();
    await chat.configure(chat.revision, 'fixture');
    await push(51, 15, 7, 604);
    final row = (await db.messages(15)).single;
    expect(row.id, 604);
    expect(row.status, MessageStatus.sent);
    expect(await db.dequeueOutbox(), isEmpty);
    expect(client.requests, hasLength(1));
  });

  for (final step in [2, 3]) {
    test('A push at route check $step wins the final cid check', () async {
      await repo.sendText(15, 'test');
      storage.pushAt = step;
      storage.afterRoute =
          () => client.pushes.add(
            IncomingMessage(
              chatId: 51,
              sender: 7,
              messageId: 605,
              text: 'test',
              cid: client.requests.first.cid,
              raw: Uint8List(0),
            ),
          );
      await repo.drainOutbox();
      expect((await db.messages(15)).single.id, 605);
      expect(client.requests, hasLength(1));
      expect(await db.dequeueOutbox(), isEmpty);
    });
  }

  test(
    'A legacy chat verifier remains effective after LOGIN supplies a peer',
    () async {
      await db.upsertChat(const MaxChat(id: 19, serverChatId: 77));
      await repo.sendText(19, 'legacy');
      const key = 'maxim_dm_v1_7_chat_19';
      final before = DarkChat(binding: () async => key);
      addTearDown(before.dispose);
      await before.ready;
      await before.configure(before.revision, 'fixture');
      client.sync.add([
        {
          'id': 77,
          'type': 'DIALOG',
          'status': 'ACTIVE',
          'participants': {'7': {}, '35': {}},
        },
      ]);
      client.acknowledge = true;
      await repo.drainOutbox();
      expect((await db.chat(19))?.peerUserId, 35);
      expect(await storage.darkBinding(7, 19, false, 35), key);
      expect(client.requests, hasLength(1));
      expect((await db.messages(19)).single.status, MessageStatus.held);
      expect(await db.dequeueOutbox(), isEmpty);
      await db.upsertChat(const MaxChat(id: 35, peerUserId: 35));
      await db.hideServerChat(77);
      expect(await repo.darkBindingFor(7, 35), key);
      await db.upsertChat(
        const MaxChat(id: 19, peerUserId: 35, serverChatId: 77),
      );
      final after = DarkChat(
        binding: () async => (await repo.darkBindingFor(7, 35))!,
        holdUnprotected: (key) => repo.holdUnprotected(35, key),
      );
      addTearDown(after.dispose);
      await after.ready;
      expect(after.enabled, isTrue);
      await after.configure(after.revision, 'fixture');
      await after.configure(after.revision, null);
      expect(await repo.darkBindingFor(7, 19), 'maxim_dm_v1_7_peer_35');
      await after.dispatch(
        revision: after.revision,
        text: 'new',
        deliver: (body, _) async => expect(body, 'new'),
      );
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'Conflicting legacy and peer policies pause without consuming attempts',
    () async {
      await db.upsertChat(
        const MaxChat(id: 19, peerUserId: 35, serverChatId: 77),
      );
      await repo.sendText(19, 'test');
      await vault.write(key: 'maxim_dm_v1_7_chat_19', value: 'old');
      await vault.write(key: 'maxim_dm_v1_7_peer_35', value: 'new');
      await repo.drainOutbox();
      expect(await repo.darkBindingFor(7, 19), isNull);
      expect(client.requests, hasLength(1));
      expect((await db.dequeueOutbox()).single['attempts'], 0);
    },
  );

  test(
    'Unverified text and attachment extensions never authorize retry',
    () async {
      final body = 'AQE${'A' * 80}';
      expect(isDarkText(body), isTrue);
      final old = await repo.sendText(15, body);
      await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.file,
          fileName: 'private.darkm',
          status: MaxAttachStatus.uploaded,
          fileId: 45,
        ),
        chatId: 15,
        messageLocalId: old.localId,
      );
      final chat = await policy();
      await chat.configure(chat.revision, 'fixture');
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(
        await repo.retryFailed(15, old.localId!, confirmHeld: true),
        isFalse,
      );
      await repo.drainOutbox();
      final held = (await db.messages(15)).single;
      expect(held.text, body);
      expect(held.status, MessageStatus.held);
      expect(held.attaches.single.fileId, 45);
      expect(client.requests, hasLength(1));
      await chat.configure(chat.revision, null);
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
      expect(await repo.retryFailed(15, old.localId!), isFalse);
      expect(
        await repo.retryFailed(15, old.localId!, confirmHeld: true),
        isTrue,
      );
      await repo.drainOutbox();
      expect(client.requests, hasLength(2));
      expect(client.requests.last.cid, client.requests.first.cid);
    },
  );

  test(
    'Encrypted rows retry under the matching policy even when locked',
    () async {
      final chat = await policy();
      await chat.configure(chat.revision, 'fixture');
      await chat.dispatch(
        revision: chat.revision,
        text: 'synthetic private',
        deliver: (cipher, _) async {
          await repo.sendText(15, cipher, darkBinding: chat.deliveryBinding);
        },
      );
      await chat.lock();
      expect(chat.unlocked, isFalse);
      expect(
        (await db.dequeueOutbox()).single['text'],
        isNot('synthetic private'),
      );
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests, hasLength(2));
      expect(client.requests.first, client.requests.last);
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  test(
    'Orphan password pauses without attempts and leaves other chats usable',
    () async {
      await repo.sendText(15, 'hold');
      await repo.sendText(22, 'allowed');
      await repo.storage.writeDarkPassword(group, 'fixture');
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests.map((r) => r.chatId), [51, 15, 15]);
      final held = (await db.dequeueOutbox()).single;
      expect(held['attempts'], 0);
      expect(held['text'], 'hold');
      await repo.storage.writeDarkPassword(group, null);
      await vault.write(key: group, value: 'damaged');
      await repo.drainOutbox();
      expect(client.requests, hasLength(3));
    },
  );

  test(
    'Per-peer key holds a legacy direct message without relying on a screen',
    () async {
      await db.upsertChat(
        const MaxChat(id: 19, peerUserId: 35, serverChatId: 77),
      );
      await repo.sendText(19, 'ordinary');
      await vault.write(key: 'maxim_dm_v1_7_peer_35', value: 'enabled');
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
      expect((await db.messages(19)).single.status, MessageStatus.held);
    },
  );

  test(
    'A missing direct-chat identity cannot fall back to an ordinary key',
    () async {
      await db.upsertChat(const MaxChat(id: 19, serverChatId: 77));
      await repo.sendText(19, 'ordinary');
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
      expect((await db.dequeueOutbox()).single['attempts'], 0);
      expect((await db.messages(19)).single.status, MessageStatus.pending);
    },
  );

  test('A protection switch in progress prevents concurrent retry', () async {
    await repo.sendText(15, 'ordinary');
    final chat = await policy();
    final changing = chat.configure(chat.revision, 'fixture');
    await repo.drainOutbox();
    await changing;
    await repo.drainOutbox();
    expect(client.requests, hasLength(1));
  });

  test(
    'A skipped encrypted retry automatically resumes after a policy lock',
    () async {
      final chat = await policy();
      await chat.configure(chat.revision, 'fixture');
      await chat.dispatch(
        revision: chat.revision,
        text: 'private',
        deliver: (body, _) async {
          await repo.sendText(15, body, darkBinding: chat.deliveryBinding);
        },
      );
      await chat.lock();
      client.acknowledge = true;
      final unlocking = chat.configure(chat.revision, 'fixture');
      await repo.drainOutbox();
      await unlocking;
      await client.secondRequest.future.timeout(const Duration(seconds: 3));
      await repo.drainOutbox();
      expect(client.requests, hasLength(2));
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  test(
    'Slow ordinary retry leaves pushes and other actions responsive',
    () async {
      await repo.sendText(15, 'ordinary');
      final chat = await policy();
      final other = DarkChat(
        binding: () async => 'maxim_dm_v1_7_chat_22',
        holdUnprotected: (key) => repo.holdUnprotected(22, key),
      );
      addTearDown(other.dispose);
      await other.ready;
      client.hold = Completer<void>();
      final sending = repo.drainOutbox();
      try {
        await client.secondRequest.future.timeout(const Duration(seconds: 3));
        await push(15, 22, 8, 606);
        expect((await db.messages(22)).single.id, 606);
        await chat.dispatch(
          revision: chat.revision,
          text: 'another',
          deliver: (body, _) async => expect(body, 'another'),
        );
        await other.configure(other.revision, 'fixture');
        expect(other.enabled, isTrue);
        expect(client.hold!.isCompleted, isFalse);
      } finally {
        client.hold!.complete();
        await sending;
      }
    },
  );

  test(
    'Protection cannot be reported active during a pending ordinary retry',
    () async {
      await repo.sendText(15, 'ordinary');
      final chat = await policy();
      client.hold = Completer<void>();
      final sending = repo.drainOutbox();
      try {
        await client.secondRequest.future.timeout(const Duration(seconds: 3));
        await expectLater(
          chat.configure(chat.revision, 'fixture'),
          throwsA(isA<DarkChatError>()),
        );
        expect(chat.enabled, isFalse);
      } finally {
        client.hold!.complete();
        await sending;
      }
      await chat.configure(chat.revision, 'fixture');
      await repo.drainOutbox();
      expect(chat.enabled, isTrue);
      expect(client.requests, hasLength(2));
    },
  );

  test(
    'A durable hold survives closing SQLite with the cid and file intact',
    () async {
      final dir = await Directory.systemTemp.createTemp('maxim-test-held-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/durable.db';
      final first = await AppDatabase.openAt(path);
      try {
        await first.upsertChat(
          const MaxChat(id: 15, serverChatId: 51, isGroup: true),
        );
        await first.insertMessage(
          const MaxMessage(
            chatId: 15,
            localId: 'held',
            senderId: 7,
            timeMs: 10,
            text: 'caption',
            direction: MessageDirection.outgoing,
            status: MessageStatus.pending,
          ),
          cid: 123,
        );
        await first.insertAttach(
          const MaxAttach(
            type: MaxAttachType.file,
            fileId: 9,
            status: MaxAttachStatus.uploaded,
          ),
          chatId: 15,
          messageLocalId: 'held',
        );
        await first.enqueueOutbox(localId: 'held', chatId: 15, text: 'caption');
        await first.holdUnprotected(owner: 7, chatId: 15, binding: group);
      } finally {
        await first.close();
      }
      final reopened = await AppDatabase.openAt(path);
      addTearDown(reopened.close);
      final row = (await reopened.messages(15)).single;
      expect(row.status, MessageStatus.held);
      expect(row.attaches.single.fileId, 9);
      expect(row.text, 'caption');
      expect(await reopened.dequeueOutbox(), isEmpty);
      expect(
        await reopened.retryUnconfirmed(
          owner: 7,
          chatId: 15,
          localId: 'held',
          binding: group,
          confirmHeld: true,
        ),
        isTrue,
      );
      expect(await reopened.pendingOutboxCid('held', 15, 7), 123);
    },
  );

  test(
    'v11 migration preserves the pending item without granting provenance',
    () async {
      final dir = await Directory.systemTemp.createTemp('maxim-test-outbox-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/prior.db';
      final old = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 11,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE messages (local_id TEXT, text TEXT)',
            );
            await db.insert('messages', {
              'local_id': 'old',
              'text': 'unchanged',
            });
          },
        ),
      );
      await old.close();
      final migrated = await AppDatabase.openAt(path);
      addTearDown(migrated.close);
      final row = (await migrated.raw.query('messages')).single;
      expect(row, {'local_id': 'old', 'text': 'unchanged', 'dm_binding': null});
    },
  );

  test(
    'Own echo clears a timed-out send, even with a stale outbox snapshot',
    () async {
      final pending = await repo.sendText(15, 'test');
      expect(await db.dequeueOutbox(), hasLength(1));
      await push(51, 15, 7, 555);
      expect(await db.pendingOutboxCid(pending.localId!, 15, 7), isNull);
      expect(await db.dequeueOutbox(), isEmpty);
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
      final sent = (await db.messages(15)).single;
      expect(sent.id, 555);
      expect(sent.localId, pending.localId);
      expect(sent.status, MessageStatus.sent);
    },
  );

  test('An echo preceding the timeout cannot be queued again', () async {
    client.hold = Completer<void>();
    final sending = repo.sendText(15, 'test');
    await client.firstRequest.future;
    await push(51, 15, 7, 555);
    client.hold!.complete();
    await sending;
    await repo.drainOutbox();
    expect(await db.dequeueOutbox(), isEmpty);
    expect((await db.messages(15)).single.status, MessageStatus.sent);
    expect(client.requests, hasLength(1));
  });

  test('LOGIN confirms an outgoing text before the queue is retried', () async {
    await repo.sendText(15, 'test');
    client.sync.add([
      {
        'id': 51,
        'type': 'CHAT',
        'status': 'ACTIVE',
        'lastMessage': {
          'sender': 7,
          'cid': client.requests.single.cid,
          'id': 555,
          'text': 'test',
        },
      },
    ]);
    await repo.drainOutbox();
    expect(await db.dequeueOutbox(), isEmpty);
    expect((await db.messages(15)).single.id, 555);
    expect(client.requests, hasLength(1));
  });

  test(
    'Same cid from another chat or sender cannot consume this send',
    () async {
      await repo.sendText(15, 'test');
      final cid = client.requests.single.cid;
      expect(cid, isNotNull);
      await push(15, 22, 7, 601);
      await push(51, 15, 17, 602);
      expect(await db.dequeueOutbox(), hasLength(1));
      await repo.drainOutbox();
      client.acknowledge = true;
      await repo.drainOutbox();
      expect(client.requests, List.filled(3, (chatId: 51, cid: cid)));
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(22)).single.id, 601);
      final history = await db.messages(15);
      expect(history, hasLength(2));
      expect(
        history.singleWhere((m) => m.direction == MessageDirection.incoming).id,
        602,
      );
      expect(
        history.singleWhere((m) => m.direction == MessageDirection.outgoing).id,
        555,
      );
    },
  );
}
