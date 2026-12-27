import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/login_chats.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// No sockets or device storage. The repositories and their SQLite tables
/// are the same ones used after a mobile LOGIN.
class _SyncClient extends Fake implements MaxClient {
  @override
  final Object callSession = Object();
  @override
  int? myProfileId = 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? lastSyncedChats;
  final pushes = StreamController<IncomingMessage>.broadcast();
  final typingChats = <int>[];
  @override
  Future<void> typing(int chatId, {bool isTyping = true}) async {
    typingChats.add(chatId);
  }

  final lookups = <int>[];
  final chatRequests = <List<int>>[];
  final profiles = <Map<String, Object?>>[];
  final refresh = <Map<String, Object?>>[];

  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();

  @override
  Future<Map<String, dynamic>> contactInfo(List<int> ids) async {
    lookups.addAll(ids);
    return {'contacts': profiles};
  }

  @override
  Future<Map<String, dynamic>> chatInfo(List<int> ids) async {
    chatRequests.add(ids);
    return {'chats': refresh};
  }
}

Map<String, Object?> _dialog(int id, int peer) => {
  'type': 'DIALOG',
  'id': id,
  'status': 'ACTIVE',
  'participants': {'7': 1, peer.toString(): 1},
};

Map<String, Object?> _group(int id) => {
  'id': id,
  'type': 'CHAT',
  'status': 'ACTIVE',
  'participants': {'7': 1, '17': 1},
  'title': 'Группа',
};

const _history = MaxMessage(
  id: 911,
  chatId: 17,
  senderId: 7,
  text: 'Из истории',
  timeMs: 120,
  direction: MessageDirection.outgoing,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late AppDatabase db;
  late _SyncClient client;
  late SecureStorage storage;
  late MessagesRepository messages;
  late ChatsRepository chats;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    client = _SyncClient();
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
    await client.pushes.close();
    await db.close();
  });

  const caption = 'Теперь в MAX! 👍 Напишите что-нибудь!';
  const notice = <String, dynamic>{
    '_type': 'CONTROL',
    'event': 'system',
    'message': caption,
  };

  test('A repeated snapshot repairs only the current placeholder', () async {
    for (final id in [77, 78]) {
      await db.upsertChat(
        MaxChat(
          id: id,
          serverChatId: id,
          peerUserId: id - 68,
          lastMessageTimeMs: id == 77 ? 180 : 200,
          lastMessagePreview: id == 77 ? '[Вложение]' : 'Уже ответил',
        ),
      );
    }
    client.lastSyncedChats = [
      for (final id in [77, 78])
        {
          ..._dialog(id, id - 68),
          'lastMessage': {
            'time': 180,
            'id': id + 100,
            'text': '',
            'attaches': [notice],
          },
        },
      {
        ..._dialog(79, 11),
        'lastMessage': {
          'time': 185,
          'id': 179,
          'attachments': [
            {'_type': 'PHOTO'},
          ],
        },
      },
    ];
    await messages.start();
    expect(await db.chats(includeArchived: true), hasLength(3));
    expect((await db.chat(77))!.lastMessagePreview, caption);
    expect((await db.chat(78))!.lastMessagePreview, 'Уже ответил');
    expect((await db.chat(79))!.lastMessagePreview, 'Фото');
  });

  test(
    'A joined push is a notice, not an unread file or a new route',
    () async {
      client.lastSyncedChats = [_dialog(77, 9)];
      await messages.start();
      final update = messages.changedChats.firstWhere((id) => id == 77);
      for (final id in [76, 77]) {
        client.pushes.add(
          IncomingMessage(
            chatId: id,
            messageId: id + 100,
            sender: 9,
            timeMs: 190,
            text: '',
            attaches: const [notice],
            raw: Uint8List(0),
          ),
        );
      }
      await update.timeout(const Duration(seconds: 3));
      expect(await db.chat(76), isNull);
      final chat = (await db.chat(77))!;
      expect(chat.lastMessagePreview, caption);
      expect(chat.unreadCount, 0);
      final msg = (await messages.localHistory(77)).single;
      expect(msg.text, caption);
      expect(msg.attaches, isEmpty);

      final real = messages.changedChats.firstWhere((id) => id == 77);
      client.pushes.add(
        IncomingMessage(
          chatId: 77,
          messageId: 201,
          sender: 9,
          timeMs: 201,
          text: caption,
          raw: Uint8List(0),
        ),
      );
      await real.timeout(const Duration(seconds: 3));
      expect((await db.chat(77))!.unreadCount, 1);
    },
  );

  test(
    'LOGIN photos require an existing direct chat and a confirmed peer',
    () async {
      const url = 'https://i.oneme.ru/portrait';
      await db.upsertChat(
        const MaxChat(
          id: 71,
          serverChatId: 71,
          peerUserId: 17,
          title: 'Моё имя',
          nameLocked: true,
        ),
      );
      client.lastSyncedChats = withDialogProfiles(
        [_dialog(71, 17), _group(72), _dialog(73, 18)],
        [
          {
            'contact': {'id': 17, 'name': 'Другое имя', 'baseUrl': url},
          },
          {'id': 19, 'name': 'Контакт без диалога', 'baseUrl': url},
          {'id': 18, 'baseUrl': 'file:///private'},
        ],
        7,
      );
      await messages.start();
      expect(await db.chats(includeArchived: true), hasLength(3));
      expect((await db.chat(71))!.title, 'Моё имя');
      expect((await db.chat(71))!.avatarUrl, url);
      expect((await db.chat(72))!.avatarUrl, isNull);
      expect((await db.chat(73))!.avatarUrl, isNull);
    },
  );

  test('An unconfirmed owner cannot import a LOGIN page', () async {
    await storage.writeMyUserId(99);
    client.lastSyncedChats = [_dialog(29, 17), _group(31)];
    await messages.start();
    expect(await db.chats(includeArchived: true), isEmpty);
    expect(client.lookups, isEmpty);
  });

  test(
    'Empty IDs and unrelated dialog participants cannot create rows',
    () async {
      client.lastSyncedChats = [
        null,
        for (final id in [null, 0, '', '12', 10.5]) {..._group(1), 'id': id},
        _dialog(14, 0),
        {'id': 23},
        {
          'id': 24,
          'participants': {'7': 1, '8': 1},
        },
        {'id': 25, 'type': 'DIALOG'},
        {'id': 26, 'type': 'DIALOG', 'participants': {}},
        {
          ..._dialog(15, 17),
          'participants': {'13': 1, '17': 1},
        },
        {
          ..._dialog(16, 17),
          'participants': {'7': 1, '13': 1, '17': 1},
        },
        _group(-354),
      ];
      await messages.start();
      final row = (await chats.listLocal()).single;
      expect(row.serverChatId, -354);
      expect(row.isGroup, isTrue);
      expect(row.peerUserId, isNull);
      expect(client.lookups, isEmpty);
      await expectLater(chats.localIdForPeer(0), throwsStateError);
      await expectLater(chats.localIdForPeer(7), throwsStateError);
    },
  );

  test(
    'Explicit hiding wins over stale copies and retains local history',
    () async {
      for (final id in [17, 18, 19, 20, 21]) {
        await db.upsertChat(
          MaxChat(
            id: id,
            serverChatId: 100 + id,
            unreadCount: 3,
            isArchived: id == 18,
          ),
        );
      }
      await db.insertMessage(_history);
      client.lastSyncedChats = [
        {'id': 117, 'status': 'HIDDEN'},
        _group(117),
        {'id': 118, 'deleted': true},
        _group(119),
        {'id': 119, 'status': 'DELETED'},
        {'id': 120, 'removed': true},
        {'id': 501, 'status': 'LEFT'},
      ];
      await messages.start();
      expect((await chats.listLocal()).single.id, 21);
      expect(await db.archivedChats(), isEmpty);
      expect((await db.chat(17))!.unreadCount, 0);
      expect((await messages.localHistory(17)).single.text, _history.text);
      expect(await db.chatCounts(), (visible: 1, hidden: 5));
    },
  );

  test(
    'Contact names are looked up by peer ID, never by row or group ID',
    () async {
      await db.upsertContact(const MaxContact(id: 50, name: 'Посторонний'));
      await db.upsertContact(const MaxContact(id: 17, name: 'Собеседник'));
      await db.upsertChat(
        const MaxChat(id: 50, serverChatId: 50, peerUserId: 17),
      );
      await db.upsertChat(
        const MaxChat(id: 17, isGroup: true, serverChatId: 17),
      );
      final rows = await chats.listLocal();
      expect(rows.singleWhere((c) => c.id == 50).title, 'Собеседник');
      expect(rows.singleWhere((c) => c.id == 17).title, isNull);
      expect(await chats.localIdForPeer(17), 50);
      expect(await db.chatCounts(), (visible: 2, hidden: 0));
    },
  );

  test(
    'Server and peer ID collision keeps both routes and the correct history',
    () async {
      await db.upsertContact(const MaxContact(id: 17, name: 'Локальное имя'));
      expect(await chats.localIdForPeer(17), 17);
      await db.setChatLocalName(17, 'Моё имя');
      await db.insertMessage(_history);
      client.lastSyncedChats = [_group(17), _dialog(500, 17)];
      await messages.start();
      final dialog = (await db.chatByServerId(500))!;
      final group = (await db.chatByServerId(17))!;
      expect(dialog.id, 17);
      expect(dialog.peerUserId, 17);
      expect(dialog.title, 'Моё имя');
      expect(group.isGroup, isTrue);
      expect(group.id, isNot(dialog.id));
      expect(await messages.localHistory(group.id), isEmpty);
      expect(
        (await messages.localHistory(dialog.id)).single.text,
        _history.text,
      );
      expect(client.lookups, isEmpty);
      final update = messages.changedChats.firstWhere((id) => id == group.id);
      client.pushes.add(
        IncomingMessage(
          chatId: 17,
          text: 'Только группе',
          messageId: 937,
          sender: 17,
          timeMs: 190,
          raw: Uint8List(0),
        ),
      );
      await update.timeout(const Duration(seconds: 3));
      expect((await messages.localHistory(group.id)).single.id, 937);
      expect((await messages.localHistory(dialog.id)).single.id, 911);
    },
  );

  test(
    'Names are resolved only for the confirmed peer, including new rows',
    () async {
      client.profiles.addAll([
        {'id': 7, 'name': 'Это я'},
        {'id': 500, 'name': 'Не тот'},
        {
          'contact': {
            'id': 17,
            'name': 'Собеседник',
            'baseUrl': 'https://i.oneme.ru/p',
          },
        },
      ]);
      client.lastSyncedChats = [_dialog(500, 17), _group(501)];
      final renamed =
          messages.changedChats.where((id) => id == 0).take(2).toList();
      await messages.start();
      await renamed.timeout(const Duration(seconds: 3));
      expect(client.lookups, [17]);
      expect((await db.chatByServerId(500))!.title, 'Собеседник');
      expect((await db.chatByServerId(500))!.avatarUrl, 'https://i.oneme.ru/p');
      expect((await db.chatByServerId(501))!.title, 'Группа');
    },
  );

  test(
    'Refreshing only known routes ignores unrelated rows and stale previews',
    () async {
      await db.upsertChat(
        const MaxChat(
          id: 23,
          serverChatId: 523,
          isGroup: true,
          unreadCount: 5,
          lastMessageTimeMs: 103,
          lastMessagePreview: 'Новое',
        ),
      );
      await db.upsertChat(const MaxChat(id: 88, peerUserId: 88));
      await messages.start();
      client.currentState = MaxConnectionState.connected;
      client.refresh.addAll([
        _group(600),
        {
          ..._group(523),
          'newMessages': 1,
          'lastMessage': {'time': 80, 'text': 'Старое'},
        },
      ]);
      await messages.refreshChats();
      expect(client.chatRequests, [
        [523],
      ]);
      expect(await db.chatByServerId(600), isNull);
      expect((await db.chat(23))!.lastMessagePreview, 'Новое');
      expect((await db.chat(23))!.unreadCount, 5);
    },
  );

  test(
    'Media is restored once, without reviving deleted messages or inflating unread counts',
    () async {
      final file = {
        'id': 911,
        'time': 103,
        'sender': 17,
        'attaches': [
          {'_type': 'FILE', 'name': 'sample.txt', 'fileId': 212},
        ],
      };
      final rows = [
        {
          ..._group(29),
          'lastMessage': {...file, 'id': 'bad'},
        },
        {..._group(30), 'lastMessage': file, 'newMessages': 2},
        {
          ..._group(40),
          'lastMessage': {...file, 'id': 912, 'deleted': true},
        },
      ];
      client.lastSyncedChats = rows;
      await messages.start();
      client.currentState = MaxConnectionState.connected;
      client.refresh.addAll(rows);
      await messages.refreshChats();
      final history = await messages.localHistory(30);
      expect(history.single.id, 911);
      expect(history.single.attaches, hasLength(1));
      expect((await db.chat(30))!.unreadCount, 2);
      expect(await messages.localHistory(40), isEmpty);
      expect((await db.chat(40))!.lastMessagePreview, isEmpty);
    },
  );
  test(
    'A late push cannot recreate a hidden chat outside the cached page',
    () async {
      client.lastSyncedChats = [
        {'id': 553, 'status': 'HIDDEN'},
        _group(10),
      ];
      await messages.start();
      final done = messages.changedChats.firstWhere((id) => id == 10);
      for (final id in [553, 10]) {
        client.pushes.add(
          IncomingMessage(
            chatId: id,
            text: 'Входящее',
            messageId: 1000 + id,
            sender: 17,
            timeMs: 195,
            raw: Uint8List(0),
          ),
        );
      }
      await done.timeout(const Duration(seconds: 3));
      expect((await chats.listLocal()).single.serverChatId, 10);
      expect(await db.isProcessed(1553), isFalse);
    },
  );

  test('Latest page keeps chronological order', () async {
    await db.upsertChat(const MaxChat(id: 13, serverChatId: 13));
    for (final id in [1, 2, 3]) {
      await db.insertMessage(
        MaxMessage(
          id: id,
          chatId: 13,
          senderId: 17,
          text: 'Текст',
          timeMs: id,
          direction: MessageDirection.incoming,
        ),
      );
    }
    expect((await messages.localHistory(13, limit: 2)).map((e) => e.id), [
      2,
      3,
    ]);
  });
  test(
    'Typing only uses the server route confirmed for the open chat',
    () async {
      await db.upsertChat(const MaxChat(id: 17, peerUserId: 17));
      await db.upsertChat(
        const MaxChat(id: 18, serverChatId: 17, isGroup: true),
      );
      await messages.sendTyping(17);
      expect(client.typingChats, isEmpty);
      await db.setServerChatId(17, 550);
      await messages.sendTyping(17);
      await db.hideServerChat(550);
      await messages.sendTyping(17);
      expect(client.typingChats, [550]);
    },
  );
}
