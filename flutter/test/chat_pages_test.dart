import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chat_folders.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/chats_list_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> _dialog(int id, int peer) => {
  'type': 'DIALOG',
  'status': 'ACTIVE',
  'id': id,
  'participants': {'7': 1, peer.toString(): 1},
  'lastMessage': {'time': 123, 'text': 'Прежняя переписка'},
};

class _PagesClient extends Fake implements MaxClient {
  @override
  int myProfileId = 7;
  @override
  Object callSession = Object();
  @override
  List<dynamic> lastSyncedChats = [
    for (var id = 1; id <= 40; id++) {'type': 'CHAT', 'id': id},
  ];
  final markers = <int>[];
  final histories = <int>[];
  late Future<Map<String, dynamic>> Function(int) reply;

  @override
  Future<Map<String, dynamic>> chatPage({required int marker, int count = 40}) {
    expect(count, 40);
    markers.add(marker);
    return reply(marker);
  }

  @override
  Future<Map<String, dynamic>> contactInfo(List<int> ids) async => {};

  @override
  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async {
    histories.add(chatId);
    return [
      {
        'id': 84,
        'chatId': chatId,
        'sender': 17,
        'time': 120,
        'text': 'До первого входа',
      },
    ];
  }
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async {
    await ref.watch(messagesRepositoryProvider.future);
    return const [MaxChat(id: 11, title: 'Дом', isGroup: true)];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late AppDatabase db;
  late _PagesClient client;
  late MessagesRepository messages;
  late SecureStorage storage;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    client = _PagesClient();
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
    await db.close();
  });

  test(
    'finds a dialog beyond LOGIN without sending or mixing up an ID collision',
    () async {
      await db.upsertChat(
        const MaxChat(id: 17, serverChatId: 17, isGroup: true),
      );
      final chats = ChatsRepository(client: client, db: db);
      final localId = await chats.localIdForPeer(17);
      expect(localId, isNot(17));
      client.reply =
          (marker) async =>
              marker == 0
                  ? {'chats': client.lastSyncedChats, 'marker': 820}
                  : {
                    'chats': [_dialog(880, 17)],
                    'marker': 790,
                  };
      await messages.syncHistory(localId);
      expect(client.markers, [0, 820]);
      expect(client.histories, [880]);
      expect((await db.chat(localId))!.serverChatId, 880);
      expect((await db.chat(localId))!.lastMessagePreview, 'Прежняя переписка');
      expect((await db.chat(17))!.isGroup, isTrue);
      expect(await chats.localIdForPeer(17), localId);
      expect((await db.messages(localId)).single.text, 'До первого входа');
      expect(await db.messages(17), isEmpty);
      await messages.findEarlierDialog(localId, 17);
      expect(client.markers, [0, 820]);
    },
  );

  test(
    'no scan for a short LOGIN, an unknown address or hidden dialog',
    () async {
      await db.upsertChat(const MaxChat(id: 22, peerUserId: 17));
      client.lastSyncedChats.removeLast();
      await messages.findEarlierDialog(22, 17);
      client.lastSyncedChats.add({'id': 40, 'type': 'CHAT'});
      await messages.findEarlierDialog(22, 55);
      await db.upsertChat(
        const MaxChat(id: 22, peerUserId: 17, isHidden: true),
      );
      await messages.findEarlierDialog(22, 17);
      expect(client.markers, isEmpty);
    },
  );

  test(
    'pages cannot revive hidden chats, overwrite current data or bind saved messages',
    () async {
      await db.hideServerChat(71);
      await db.upsertChat(
        const MaxChat(id: 22, peerUserId: 17, serverChatId: 70, unreadCount: 0),
      );
      client.reply =
          (marker) async => {
            'chats': [
              {..._dialog(70, 17), 'newMessages': 9},
              _dialog(71, 18),
              _dialog(0, 9),
              {..._dialog(73, 19), 'status': 'DELETED'},
              _dialog(74, 20),
              _dialog(74, 21),
              {
                ..._dialog(75, 22),
                'participants': {'8': 1, '22': 1},
              },
            ],
            'marker': 0,
          };
      expect(await messages.loadMoreChats(), isFalse);
      expect((await db.chatByServerId(71))!.isHidden, isTrue);
      expect((await db.chat(22))!.unreadCount, 0);
      expect((await db.chats()).map((c) => c.id), [22]);
      expect(await messages.loadMoreChats(), isFalse);
      expect(client.markers, [0]);
    },
  );

  test(
    'concurrent reads share a page, reject malformed data and stop on cursor cycles',
    () async {
      client.reply = (_) async => {'chats': [], 'marker': 'invalid'};
      await expectLater(messages.loadMoreChats(), throwsA(isA<MaxError>()));
      client.reply =
          (marker) async => {
            'chats': [],
            'marker':
                marker == 44
                    ? 20
                    : marker == 20
                    ? 44
                    : 20,
          };
      expect(
        await Future.wait([messages.loadMoreChats(), messages.loadMoreChats()]),
        [true, true],
      );
      expect(await messages.loadMoreChats(), isTrue);
      expect(await messages.loadMoreChats(), isFalse);
      expect(await messages.loadMoreChats(), isFalse);
      expect(client.markers, [0, 0, 20, 44]);
      client.callSession = Object();
      expect(await messages.loadMoreChats(), isTrue);
      expect(client.markers.last, 0);
    },
  );

  test(
    'a delayed reply cannot write across relogin or reset the new cursor',
    () async {
      final delayed = Completer<Map<String, dynamic>>();
      final sent = Completer<void>();
      client.reply = (_) {
        sent.complete();
        return delayed.future;
      };
      final old = messages.loadMoreChats();
      await sent.future;
      client.callSession = Object();
      client.reply = (_) async => {'chats': [], 'marker': 51};
      expect(await messages.loadMoreChats(), isTrue);
      delayed.complete({
        'chats': [_dialog(60, 22)],
        'marker': 100,
      });
      await expectLater(old, throwsA(isA<MaxNotConnected>()));
      expect(await db.chatByServerId(60), isNull);
      expect(await messages.loadMoreChats(), isFalse);
      expect(client.markers, [0, 0, 51]);
    },
  );

  test(
    'older chat list refreshes a stale preview but preserves local choices',
    () async {
      await db.upsertChat(
        const MaxChat(
          id: 22,
          peerUserId: 17,
          serverChatId: 70,
          title: 'Моё имя',
          nameLocked: true,
          unreadCount: 3,
          lastMessageTimeMs: 88,
          lastMessagePreview: 'Вчера',
        ),
      );
      client.reply =
          (_) async => {
            'chats': [
              {
                ..._dialog(70, 17),
                'newMessages': 9,
                'lastMessage': {'sender': 17, 'time': 120, 'text': 'Сегодня'},
              },
            ],
            'marker': 19,
          };
      await messages.loadMoreChats();
      final chat = (await db.chat(22))!;
      expect(chat.title, 'Моё имя');
      expect(chat.lastMessagePreview, 'Сегодня');
      expect(chat.unreadCount, 3);
      client.reply =
          (_) async => {
            'chats': [
              {
                ..._dialog(70, 18),
                'lastMessage': {
                  'sender': 7,
                  'time': 130,
                  'text': 'Чужой диалог',
                },
              },
            ],
            'marker': 0,
          };
      await messages.loadMoreChats();
      expect((await db.chat(22))!.lastMessagePreview, 'Сегодня');
    },
  );

  test('storage ownership must agree before paging', () async {
    await storage.writeMyUserId(88);
    await expectLater(
      messages.loadMoreChats(),
      throwsA(isA<MaxNotConnected>()),
    );
    expect(client.markers, isEmpty);
  });

  test('contact lookup has a budget and the next attempt continues', () async {
    await db.upsertChat(const MaxChat(id: 8, peerUserId: 99));
    client.reply =
        (marker) async => {
          'chats': [if (marker == 5) _dialog(200, 99)],
          'marker': marker + 1,
        };
    await messages.syncHistory(8);
    expect(client.markers, [0, 1, 2, 3, 4]);
    expect((await db.chat(8))!.serverChatId, isNull);
    expect(messages.hasEarlier(8), isTrue);
    await messages.loadOlder(8);
    expect(client.markers.last, 5);
    expect(client.histories, [200]);
    expect((await db.chat(8))!.serverChatId, 200);
  });

  testWidgets(
    'the All tab allows retrying a failed page without losing the list',
    (tester) async {
      client.reply = (_) async => throw const MaxNotConnected('offline');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsListProvider.overrideWith(_Chats.new),
            chatFoldersProvider.overrideWithValue([]),
            messagesRepositoryProvider.overrideWith((_) async => messages),
            connectionStateProvider.overrideWith(
              (_) => Stream.value(MaxConnectionState.connected),
            ),
            canRefreshChatsProvider.overrideWithValue(true),
          ],
          child: const MaterialApp(home: ChatsListScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Загрузить ещё чаты'));
      await tester.pumpAndSettle();
      expect(find.text('Дом'), findsOneWidget);
      client.reply = (_) async => {'chats': [], 'marker': 0};
      await tester.tap(find.text('Загрузить чаты ещё раз'));
      await tester.pumpAndSettle();
      expect(find.text('Загрузить чаты ещё раз'), findsNothing);
      expect(find.text('Загрузить ещё чаты'), findsNothing);
      expect(client.markers, [0, 0]);
    },
  );
}
