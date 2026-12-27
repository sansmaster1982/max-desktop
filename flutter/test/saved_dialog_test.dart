import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/ordinary_call.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _saved = <String, Object?>{
  'id': 0,
  'type': 'DIALOG',
  'status': 'ACTIVE',
  'participants': {'7': 1},
  'participantsCount': 1,
};

/// Only synthetic session state, in-memory SQLite and fake frames.
class _Client extends Fake implements MaxClient {
  @override
  int? myProfileId = 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? lastSyncedChats = [_saved];
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  final snapshots = StreamController<List<dynamic>>.broadcast(sync: true);
  final histories = <int>[];
  final extraHistory = <Map<String, dynamic>>[];
  void Function()? beforeHistoryReturns;
  final sends = <({int? chat, int? peer, int? cid})>[];

  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => snapshots.stream;
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();
  @override
  Future<Map<String, dynamic>> contactInfo(List<int> ids) async => {
    'contacts': [
      {'id': 7, 'name': 'Имя владельца'},
    ],
  };

  @override
  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async {
    histories.add(chatId);
    beforeHistoryReturns?.call();
    return [
      {'id': 21, 'sender': 7, 'chatId': 0, 'text': 'Заметка', 'time': 200},
      ...extraHistory,
    ];
  }

  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    sends.add((chat: chatId, peer: peerUserId, cid: cid));
    return {
      'chatId': 0,
      'message': {'chatId': 0, 'sender': 7, 'id': 22, 'cid': cid, 'text': text},
    };
  }

  void push(int sender, int id, {int? cid}) {
    pushes.add(
      IncomingMessage(
        chatId: 0,
        messageId: id,
        sender: sender,
        timeMs: 300 + id,
        text: 'Запись $id',
        raw: Uint8List(0),
        cid: cid,
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late _Client client;
  late AppDatabase db;
  late MessagesRepository messages;
  late ChatsRepository chats;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    client = _Client();
    chats = ChatsRepository(client: client, db: db);
    messages = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
  });

  tearDown(() async {
    await messages.stop();
    messages.uploader.close();
    await client.snapshots.close();
    await client.pushes.close();
    await db.close();
  });

  Future<MaxChat> open() async {
    await messages.start();
    final row = (await chats.listLocal()).single;
    expect(row.isSaved, isTrue);
    expect(row.id, isNot(0));
    expect(row.serverChatId, 0);
    expect(row.peerUserId, 7);
    expect(row.title, 'Избранное');
    return row;
  }

  // Snapshots and pushes share a serialized queue. Wait for the snapshot
  // following any pending pushes instead of guessing a sleep duration.
  Future<void> snapshot(List<dynamic> rows) async {
    final update = messages.changedChats.firstWhere((id) => id == 0);
    client.snapshots.add(rows);
    await update.timeout(const Duration(seconds: 3));
  }

  test(
    'A repeated snapshot keeps one owner-bound row and its local ID',
    () async {
      final row = await open();
      await snapshot([_saved]);
      final saved = (await chats.listLocal()).single;
      expect(saved.id, row.id);
      expect(saved.title, 'Избранное');
      expect(await db.chat(0), isNull);
    },
  );

  for (final entry
      in <String, List<dynamic>>{
        'missing participants': [Map.of(_saved)..remove('participants')],
        'foreign participant': [
          {
            ..._saved,
            'participants': {'8': 1},
          },
        ],
        'extra participant': [
          {
            ..._saved,
            'participants': {'7': 1, '8': 1},
          },
        ],
        'contradictory count': [
          {..._saved, 'participantsCount': 2},
        ],
        'group': [
          {..._saved, 'type': 'CHAT'},
        ],
        'foreign last message': [
          {
            ..._saved,
            'lastMessage': {'sender': 8, 'text': 'Чужое'},
          },
        ],
        'duplicate zero': [_saved, _saved],
        'hidden': [
          {..._saved, 'status': 'HIDDEN'},
        ],
      }.entries) {
    test('Saved Messages rejects ${entry.key}', () async {
      client.lastSyncedChats = entry.value;
      await messages.start();
      expect(await chats.listLocal(), isEmpty);
      expect(client.sends, isEmpty);
      expect(client.histories, isEmpty);
    });
  }

  test('A different authenticated owner cannot adopt the saved row', () async {
    client.myProfileId = 8;
    await messages.start();
    expect(await chats.listLocal(), isEmpty);
  });

  test('Owner push alone does not create a saved route', () async {
    client.lastSyncedChats = [];
    await messages.start();
    client.push(7, 26);
    await snapshot([]);
    expect(await chats.listLocal(), isEmpty);
    expect(await db.isProcessed(26), isFalse);
  });

  test(
    'A cached row without current session proof cannot send or fetch',
    () async {
      const local = MaxChat(
        id: -7,
        serverChatId: 0,
        peerUserId: 7,
        title: 'Избранное',
      );
      await db.upsertChat(local);
      client.lastSyncedChats = [];
      await messages.start();
      await messages.syncHistory(local.id);
      await expectLater(
        messages.sendText(local.id, 'Запись'),
        throwsA(isA<MaxError>()),
      );
      expect(client.histories, isEmpty);
      expect(client.sends, isEmpty);
      expect(await messages.localHistory(local.id), isEmpty);
    },
  );

  test(
    'Outbox retry keeps the original client ID and the self route',
    () async {
      final row = await open();
      final queued = MaxMessage(
        chatId: row.id,
        senderId: 7,
        text: 'Запись',
        timeMs: 100,
        direction: MessageDirection.outgoing,
        status: MessageStatus.pending,
        localId: 'saved-note',
      );
      await db.insertMessage(queued, cid: 123);
      await db.enqueueOutbox(
        localId: queued.localId!,
        chatId: row.id,
        text: queued.text,
      );
      client.currentState = MaxConnectionState.connected;
      await messages.drainOutbox();
      await messages.drainOutbox();
      expect(client.sends.single, (chat: null, peer: 7, cid: 123));
      expect(
        (await messages.localHistory(row.id)).single.status,
        MessageStatus.sent,
      );
    },
  );

  test(
    'Foreign, misrouted or fractional identities cannot replace a saved note',
    () async {
      final row = await open();
      const other = {'text': 'Чужая запись', 'time': 500};
      client.extraHistory.addAll([
        {...other, 'id': 31, 'sender': 8, 'chatId': 0},
        {...other, 'id': 32, 'sender': 7, 'chatId': 5},
        {...other, 'id': 33, 'sender': 7.9, 'chatId': 0},
        {...other, 'id': 34, 'sender': 7, 'chatId': 0.0},
        {...other, 'id': 35, 'chatId': 0},
      ]);
      final result = await messages.syncHistory(row.id);
      expect(result.single.id, 21);
      expect((await messages.localHistory(row.id)).single.id, 21);
      expect((await chats.get(row.id))?.lastMessagePreview, 'Заметка');
    },
  );

  test(
    'A late history response cannot write after an account switch',
    () async {
      final row = await open();
      client.beforeHistoryReturns = () => client.myProfileId = 8;
      await messages.syncHistory(row.id);
      expect(client.histories, [0]);
      expect(await messages.localHistory(row.id), isEmpty);
    },
  );

  test(
    'History uses chat zero and writes target only the confirmed owner',
    () async {
      final row = await open();
      client.currentState = MaxConnectionState.connected;
      await messages.syncHistory(row.id);
      expect(client.histories, [0]);
      expect((await messages.localHistory(row.id)).single.id, 21);
      final sent = await messages.sendText(row.id, 'Запись 22');
      expect(sent.status, MessageStatus.sent);
      final request = client.sends.single;
      expect(request.chat, isNull);
      expect(request.peer, 7);
      expect(request.cid, isNotNull);
      client.push(7, 22, cid: request.cid);
      client.push(7, 22, cid: request.cid);
      await snapshot([_saved]);
      expect(
        (await messages.localHistory(row.id)).map((m) => m.id),
        unorderedEquals([21, 22]),
      );
      expect((await chats.listLocal()).single.serverChatId, 0);
    },
  );

  test(
    'Foreign push is ignored, owner push is outgoing and deduplicated',
    () async {
      final row = await open();
      client.push(8, 23);
      client.push(7, 24);
      client.push(7, 24);
      await snapshot([_saved]);
      final note = (await messages.localHistory(row.id)).single;
      expect(note.id, 24);
      expect(note.direction, MessageDirection.outgoing);
      expect((await chats.listLocal()).single.unreadCount, 0);
      expect(await db.isProcessed(23), isFalse);
    },
  );

  test('The owner is not an audio or video call recipient', () async {
    final row = await open();
    for (final video in [false, true]) {
      final result = await runOrdinaryCall(
        client: client,
        check: false,
        video: video,
        peerUserId: row.peerUserId,
        title: 'Избранное',
      );
      expect(result, 'Выберите собеседника для личного звонка.');
    }
  });
}
