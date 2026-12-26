import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/chat_folders.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/folders_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Client extends Fake implements MaxClient {
  _Client(this.myProfileId);

  @override
  int? myProfileId;

  @override
  Object? callSession = Object();
}

MaxFrame _frame(int opcode, Object? data, {int cmd = 1}) => MaxFrame(
  cmd: cmd,
  seq: 3,
  opcode: opcode,
  body: Uint8List(0),
  decoded: data,
);

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 13, serverChatId: 391, title: 'Работа'),
    MaxChat(id: -34, serverChatId: 13, title: 'Семья'),
    MaxChat(id: 51, isHidden: true, title: 'Скрытый'),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<ProviderContainer> open(
    _Client client, [
    AccountFolderReader? reader,
  ]) async {
    final scope = ProviderContainer(
      overrides: [
        maxClientProvider.overrideWithValue(client),
        if (reader != null) folderReaderProvider.overrideWithValue(reader),
      ],
    );
    addTearDown(scope.dispose);
    expect(scope.read(chatFoldersProvider), isEmpty);
    await scope.read(folderStoreProvider.future);
    return scope;
  }

  test('Folders are scoped to the account and use signed local IDs', () async {
    final client = _Client(7);
    final first = await open(client);
    final store = first.read(folderStoreProvider.notifier);
    await store.save(
      name: '  Личное  ',
      chatIds: {13, -34, -0x4000000000000000},
    );
    final id = first.read(chatFoldersProvider).single.id;
    await expectLater(
      store.save(name: 'личное', chatIds: {45}),
      throwsFormatException,
    );
    client.myProfileId = 8;
    await expectLater(store.remove(id), throwsStateError);
    final other = await open(_Client(8));
    expect(other.read(chatFoldersProvider), isEmpty);
    await other
        .read(folderStoreProvider.notifier)
        .save(name: 'Работа', chatIds: {3});
    final again = await open(_Client(7));
    final restored = again.read(chatFoldersProvider).single;
    expect(restored.id, id);
    expect(restored.name, 'Личное');
    expect(restored.chatIds, {13, -34, -0x4000000000000000});
  });

  test('No account means an empty read and no writes', () async {
    final scope = await open(_Client(null));
    expect(scope.read(chatFoldersProvider), isEmpty);
    await expectLater(
      scope
          .read(folderStoreProvider.notifier)
          .save(name: 'Папка', chatIds: {1}),
      throwsStateError,
    );
  });

  test(
    'Types combine with OR and conditions with AND, manual exceptions win',
    () async {
      const chat = MaxChat(
        id: 1,
        peerUserId: 2,
        unreadCount: 1,
        isPinned: true,
      );
      final scope = await open(_Client(4));
      await scope
          .read(folderStoreProvider.notifier)
          .save(
            name: 'Выбор',
            chatIds: {-1},
            filters: {
              FolderFilter.personal,
              FolderFilter.group,
              FolderFilter.unread,
              FolderFilter.audible,
              FolderFilter.pinned,
            },
            excluded: {2},
          );
      final again = await open(_Client(4));
      final folder = again.read(chatFoldersProvider).single;
      expect(folder.contains(chat), isTrue);
      expect(folder.contains(chat.copyWith(isGroup: true)), isTrue);
      expect(folder.contains(chat.copyWith(isChannel: true)), isFalse);
      expect(folder.contains(chat.copyWith(isMuted: true)), isFalse);
      expect(folder.contains(chat.copyWith(unreadCount: 0)), isFalse);
      expect(folder.contains(chat.copyWith(isPinned: false)), isFalse);
      expect(folder.contains(chat.copyWith(isEmptyDialog: true)), isFalse);
      expect(folder.contains(chat.copyWith(id: 2)), isFalse);
      expect(folder.contains(const MaxChat(id: -1)), isTrue);
      expect(folder.contains(const MaxChat(id: -1, isHidden: true)), isFalse);
      expect(folder.contains(const MaxChat(id: -1, isArchived: true)), isFalse);
    },
  );

  test(
    'Manual pull fills missing folders only, uses server IDs, never replaces local folders',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'maxim_chat_folders_v1_7':
            '[{"id":"old","name":"Клуб","chatIds":[13]}]',
      });
      final client = _Client(7);
      final requests = <int>[];
      var incomplete = false;
      var sync = 13;
      final reader = AccountFolderReader(client, (
        session,
        opcode,
        payload,
      ) async {
        expect(session, same(client.callSession));
        requests.add(opcode);
        if (opcode == 272) {
          expect(payload, isEmpty);
          return _frame(opcode, {
            'folderSync': sync,
            'foldersOrder': ['all.chat.folder', 'b', 'a', 'other'],
            'folders': [
              {'id': 'all.chat.folder', 'title': ''},
              {
                'id': 'a',
                'title': 'Группы',
                'filters': [3, 0],
                'options': [0],
                'exclude': [],
                'allFilterExcludeFolders': [],
              },
              {
                'id': 'other',
                'title': 'Сложная',
                'filters': [0, 98],
              },
            ],
          });
        }
        expect(opcode, 273);
        expect(payload, {
          'folderIds': ['b'],
        });
        return _frame(opcode, {
          'folders': [
            if (!incomplete)
              {
                'id': 'b',
                'title': 'Клуб',
                'include': [13],
                'favorites': [24, 14],
              },
          ],
        });
      });
      final scope = await open(client, reader);
      final store = scope.read(folderStoreProvider.notifier);
      expect(requests, isEmpty);
      expect(await store.refreshFromMax(), 1);
      expect(requests, [272, 273]);
      final rows = scope.read(chatFoldersProvider);
      expect(rows.map((row) => row.name), ['Клуб', 'Клуб', 'Группы']);
      expect(rows.map((row) => row.fromMax), [false, true, true]);
      const local = MaxChat(id: 13, serverChatId: 391);
      const remote = MaxChat(id: -34, serverChatId: 13);
      expect(rows.first.contains(local), isTrue);
      expect(rows[1].contains(local), isFalse);
      expect(rows[1].contains(remote), isTrue);
      expect(rows[1].contains(const MaxChat(id: 13)), isFalse);
      final visible = [
        remote,
        const MaxChat(id: 1, serverChatId: 14),
        const MaxChat(id: 2, serverChatId: 24),
      ];
      rows[1].orderFavorites(visible);
      expect(visible.map((c) => c.id), [2, 1, -34]);
      expect(
        rows.last.contains(remote.copyWith(isGroup: true, unreadCount: 2)),
        isTrue,
      );
      expect(rows.last.contains(remote.copyWith(isGroup: true)), isFalse);
      await expectLater(
        store.save(id: rows[1].id, name: 'Новое', chatIds: {}),
        throwsStateError,
      );
      await store.save(id: 'old', name: 'Моя папка', chatIds: {13});
      incomplete = true;
      await expectLater(store.refreshFromMax(), throwsFormatException);
      expect(scope.read(chatFoldersProvider).length, 3);
      final fresh = (await open(_Client(7))).read(chatFoldersProvider);
      expect(fresh.map((f) => f.name), ['Моя папка', 'Клуб', 'Группы']);
      expect(fresh[1].fromMax, isTrue);
      expect(fresh[1].contains(remote), isTrue);
      expect(fresh[1].favorites, [24, 14]);
      expect(fresh.last.hideIfEmpty, isTrue);
      sync = 12;
      incomplete = false;
      await expectLater(store.refreshFromMax(), throwsFormatException);
      expect(scope.read(chatFoldersProvider).length, 3);
      expect((await open(_Client(8))).read(chatFoldersProvider), isEmpty);
    },
  );

  test('Unknown or non-empty exclusions never broaden a folder', () async {
    final client = _Client(6);
    for (final key in ['exclude', 'allFilterExcludeFolders']) {
      for (final value in [
        null,
        false,
        {},
        ['a'],
        [13],
      ]) {
        final reader = AccountFolderReader(
          client,
          (_, opcode, __) async => _frame(opcode, {
            'folderSync': 7,
            'foldersOrder': ['a'],
            'folders': [
              {
                'id': 'a',
                'title': 'С ограничениями',
                'filters': [0],
                key: value,
              },
            ],
          }),
        );
        final snapshot = await reader.read(client.callSession!);
        expect(ChatFolder.fromAccount(snapshot.folders.single), isNull);
      }
    }
  });

  test('Partial, mismatched and stale-session replies fail closed', () async {
    final client = _Client(5);
    const envelope = {
      'folderSync': 8,
      'foldersOrder': ['a'],
    };
    for (final reply in [
      _frame(272, {'folderSync': 5}),
      _frame(273, envelope),
      _frame(272, envelope, cmd: 3),
      _frame(272, {...envelope, 'error': 'error'}),
      _frame(272, {
        ...envelope,
        'foldersOrder': ['a', 'a'],
      }),
      _frame(272, {
        ...envelope,
        'folders': [
          {'id': 'b', 'title': 'Чужая'},
        ],
      }),
      _frame(272, {
        ...envelope,
        'folders': [
          {
            'id': 'a',
            'title': 'А',
            'include': [false],
          },
        ],
      }),
    ]) {
      final reader = AccountFolderReader(client, (_, opcode, __) async {
        expect(opcode, 272);
        return reply;
      });
      await expectLater(
        reader.read(client.callSession!),
        throwsFormatException,
      );
    }
    final changed = AccountFolderReader(client, (_, __, ___) async {
      client.callSession = Object();
      return _frame(272, {'folderSync': 8, 'foldersOrder': []});
    });
    await expectLater(changed.read(client.callSession!), throwsFormatException);
  });

  testWidgets(
    'Windows folder editor switches opposing rules and saves manual exclusions',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = _Client(9);
      final reader = AccountFolderReader(
        client,
        (_, opcode, __) async => _frame(opcode, {
          'folderSync': 2,
          'foldersOrder': ['a'],
          'folders': [
            {
              'id': 'a',
              'title': 'С сервера',
              'include': [13],
            },
          ],
        }),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(client),
            chatsListProvider.overrideWith(_Chats.new),
            folderReaderProvider.overrideWithValue(reader),
          ],
          child: MaterialApp(
            theme: AppTheme.dark().copyWith(platform: TargetPlatform.windows),
            home: const FoldersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(FoldersScreen)),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Обновить папки из MAX');
      expect(find.text('С сервера'), findsOneWidget);
      expect(
        tester.widget<ListTile>(find.byKey(const ValueKey('max/a'))).onTap,
        isNull,
      );
      expect(find.byTooltip('Удалить папку'), findsNothing);
      await tap('Создать папку');
      await tester.enterText(find.byType(TextFormField), 'Своя');
      await tap('Автофильтры');
      await tap('Непрочитанные');
      await tap('Прочитанные');
      await tap('Работа');
      await tap('Готово');
      final saved = scope.read(chatFoldersProvider).first;
      expect(saved.filters, {FolderFilter.read});
      expect(saved.excluded, {13});
      expect(saved.chatIds, isEmpty);
      expect(find.text('С сервера'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Create, filter chats, rename and delete only the folder', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(_Client(42)),
          chatsListProvider.overrideWith(_Chats.new),
        ],
        child: MaterialApp(theme: AppTheme.dark(), home: const FoldersScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(FoldersScreen)),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Создать папку');
    expect(find.text('Скрытый'), findsNothing);
    await tester.enterText(find.byType(TextFormField), 'Первая');
    await tester.enterText(find.byType(TextField).last, 'раб');
    await tester.pumpAndSettle();
    expect(find.text('Семья'), findsNothing);
    await tap('Работа');
    await tap('Готово');
    final first = scope.read(chatFoldersProvider).single;
    expect(first.chatIds, {13});

    await tap('Первая');
    await tester.enterText(find.byType(TextFormField), 'Важное');
    await tap('Работа');
    await tap('Семья');
    await tap('Готово');
    final edited = scope.read(chatFoldersProvider).single;
    expect(edited.id, first.id);
    expect(edited.name, 'Важное');
    expect(edited.chatIds, {-34});

    for (final action in ['Отмена', 'Удалить']) {
      await tester.tap(find.byTooltip('Удалить папку'));
      await tester.pumpAndSettle();
      expect(find.text('Все чаты останутся в общем списке.'), findsOneWidget);
      await tap(action);
      if (action == 'Отмена') expect(find.text('Важное'), findsOneWidget);
    }
    expect(scope.read(chatFoldersProvider), isEmpty);
    expect(scope.read(chatsListProvider).requireValue.map((c) => c.id), [
      13,
      -34,
      51,
    ]);
    expect(tester.takeException(), isNull);
  });
}
