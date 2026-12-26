import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/state/chat_folders.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/ui/screens/chats_list_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  @override
  List<dynamic> get lastSyncedChats => [
    for (final id in [11, 12, 13])
      {
        'id': id,
        'type': 'DIALOG',
        'status': 'ACTIVE',
        'participants': {'7': 1, '$id': 1},
        'options': switch (id) {
          12 => {'SERVICE_CHAT': true},
          13 => ['SERVICE_CHAT'],
          _ => <String>[],
        },
      },
  ];
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 15, peerUserId: 15, title: 'Антон', isEmptyDialog: true),
    MaxChat(id: 16, peerUserId: 16, title: 'Мария', unreadCount: 1),
  ];
}

void main() {
  test(
    'Empty contact keeps its route, local activity and service chats survive',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      final db = await AppDatabase.openAt(inMemoryDatabasePath);
      addTearDown(db.close);
      final repo = ChatsRepository(client: _Client(), db: db);
      final id = await repo.localIdForPeer(15);
      for (final i in [11, 12, 13, 14]) {
        await db.upsertChat(MaxChat(id: i, peerUserId: i, serverChatId: i));
      }
      await db.upsertChat(const MaxChat(id: 7, peerUserId: 7, serverChatId: 0));
      await db.upsertChat(const MaxChat(id: 16, peerUserId: 16));
      await db.insertAttach(
        const MaxAttach(type: MaxAttachType.file),
        chatId: 16,
      );
      final rows = await repo.listLocal();
      expect(rows, hasLength(7));
      expect(
        rows.where((c) => c.isEmptyDialog).map((c) => c.id),
        unorderedEquals([id, 11]),
      );
      expect(await repo.localIdForPeer(15), id);
      expect((await repo.get(id))!.peerUserId, 15);
      await db.insertMessage(
        MaxMessage(
          chatId: id,
          text: 'Привет',
          timeMs: 1,
          direction: MessageDirection.outgoing,
        ),
      );
      expect(
        (await repo.listLocal()).singleWhere((c) => c.id == id).isEmptyDialog,
        isFalse,
      );
    },
  );

  testWidgets('Only All hides the empty contact, search and folders keep it', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsListProvider.overrideWith(_Chats.new),
          chatFoldersProvider.overrideWithValue([
            const ChatFolder(id: 'p', name: 'Мои', chatIds: {15}),
          ]),
          connectionStateProvider.overrideWith(
            (_) => Stream.value(MaxConnectionState.connected),
          ),
        ],
        child: const MaterialApp(home: ChatsListScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Антон'), findsNothing);
    expect(find.text('Мария'), findsOneWidget);
    await tester.tap(find.byTooltip('Поиск'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ант');
    await tester.pumpAndSettle();
    expect(find.text('Антон'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Мои'));
    await tester.pumpAndSettle();
    expect(find.text('Антон'), findsOneWidget);
  });
}
