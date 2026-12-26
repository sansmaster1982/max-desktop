import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/state/call_history.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/contacts_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/calls_list_screen.dart';
import 'package:maxim_messenger/ui/screens/contacts_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Owner extends Fake implements MaxClient {
  @override
  int get myProfileId => 1;
  @override
  Object? callSession = Object();
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 1, title: 'Я', peerUserId: 1),
    MaxChat(id: 2, title: 'Алёна', peerUserId: 2),
    MaxChat(id: 3, title: 'Скрытый', peerUserId: 3, isHidden: true),
    MaxChat(id: 4, title: 'Канал', peerUserId: 4, isChannel: true),
    MaxChat(id: 5, title: 'Архив', peerUserId: 5, isArchived: true),
    MaxChat(id: 6, title: 'Группа', peerUserId: 6, isGroup: true),
  ];
}

class _History extends CallHistory {
  @override
  Future<List<OutgoingCall>> build() async => [
    for (int id = 1; id <= 6; id++)
      (peerId: id, video: true, started: DateTime(2025, 2, 1, 12, 34)),
  ];

  @override
  Future<void> clear() async {
    state = const AsyncData([]);
  }
}

class _People extends ContactsListController {
  @override
  Future<List<MaxContact>> build() async => [
    for (int i = 0; i < 50; i++) MaxContact(id: i + 1, name: 'Борис $i'),
    const MaxContact(id: 100, name: 'Яна'),
    const MaxContact(id: 101, name: 'Ёлкин', phone: '+7 (000) 111-22-33'),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('v10 migration preserves chats and adds the local call log', () async {
    final dir = await Directory.systemTemp.createTemp('maxim-v10-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/old.db';
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 10,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE chats (id INTEGER PRIMARY KEY, title TEXT)',
          );
          await db.insert('chats', {'id': 5, 'title': 'Старый чат'});
        },
      ),
    );
    await old.close();
    final db = await AppDatabase.openAt(path);
    addTearDown(db.close);
    final chat = await db.chat(5);
    expect(chat?.title, 'Старый чат');
    expect(chat?.isChannel, isFalse);
    expect((await db.raw.query('chats')).single['is_channel'], 0);
    expect(await db.raw.query('outgoing_calls'), isEmpty);
  });

  test(
    'bounded history is local to a profile and stores no contact or session data',
    () async {
      final dir = await Directory.systemTemp.createTemp('maxim-call-log-');
      addTearDown(() => dir.delete(recursive: true));
      Future<ProviderContainer> profile(int id) async {
        final db = await AppDatabase.openAt('${dir.path}/$id.db');
        addTearDown(db.close);
        final scope = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWith((ref) async => db)],
        );
        addTearDown(scope.dispose);
        return scope;
      }

      final first = await profile(1);
      final second = await profile(2);
      final db = await first.read(appDatabaseProvider.future);
      final seed = db.raw.batch();
      for (var i = 0; i < CallHistory.limit; i++) {
        seed.insert('outgoing_calls', {
          'peer_id': i + 10,
          'started_ms': i,
          'video': 0,
        });
      }
      await seed.commit(noResult: true);
      expect(
        await first.read(callHistoryProvider.future),
        hasLength(CallHistory.limit),
      );
      await first
          .read(callHistoryProvider.notifier)
          .record(peerId: 888, video: true);
      final saved = await first.read(callHistoryProvider.future);
      expect(saved, hasLength(CallHistory.limit));
      expect(saved.first.peerId, 888);
      expect(saved.first.video, isTrue);
      expect(saved.last.peerId, 11);
      expect(saved.last.video, isFalse);
      final rows = await db.raw.query('outgoing_calls');
      expect(rows, hasLength(CallHistory.limit));
      expect(
        rows.first.keys,
        unorderedEquals(['peer_id', 'started_ms', 'video']),
      );
      expect(await second.read(callHistoryProvider.future), isEmpty);
      await second
          .read(callHistoryProvider.notifier)
          .record(peerId: 999, video: false);
      await first.read(callHistoryProvider.notifier).clear();
      expect(await first.read(callHistoryProvider.future), isEmpty);
      expect(
        (await second.read(callHistoryProvider.future)).single.peerId,
        999,
      );
      final other = await second.read(appDatabaseProvider.future);
      await other.wipe();
      expect(await other.raw.query('outgoing_calls'), isEmpty);
    },
  );

  testWidgets(
    'recent calls only show available dialogs and require confirmation',
    (tester) async {
      final owner = _Owner();
      tester.view.physicalSize = const Size(340, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(owner),
            chatsListProvider.overrideWith(_Chats.new),
            callHistoryProvider.overrideWith(_History.new),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const CallsListScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ModuleCheck), findsNothing);
      expect(find.text('Проверить доступ'), findsNothing);
      await tester.tap(find.byTooltip('Меню звонков'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Диагностика звонков'));
      await tester.pumpAndSettle();
      expect(find.text('Проверить модуль'), findsOneWidget);
      expect(find.text('Проверить доступ'), findsOneWidget);
      if (Theme.of(tester.element(find.byType(CallsListScreen))).platform ==
          TargetPlatform.iOS) {
        expect(find.textContaining('iOS 15'), findsOneWidget);
      }
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      expect(find.byType(ModuleCheck), findsNothing);
      expect(find.text('Алёна'), findsOneWidget);
      expect(find.textContaining('Видео · 01.02'), findsOneWidget);
      expect(find.textContaining('12:34'), findsOneWidget);
      for (final name in ['Я', 'Скрытый', 'Канал', 'Архив', 'Группа']) {
        expect(find.text(name), findsNothing);
      }
      expect(find.bySemanticsLabel('Видеозвонок'), findsOneWidget);
      await tester.tap(find.byTooltip('Видеозвонок'));
      await tester.pumpAndSettle();
      expect(find.textContaining('без защиты Dark Message'), findsOneWidget);
      if (Theme.of(tester.element(find.byType(CallsListScreen))).platform ==
          TargetPlatform.windows) {
        expect(find.textContaining('микрофон и камеру'), findsOneWidget);
        expect(find.text('Разрешить и позвонить'), findsOneWidget);
      }
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Меню звонков'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Очистить историю'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Очистить'));
      await tester.pumpAndSettle();
      expect(find.text('Исходящие'), findsNothing);
      await tester.tap(find.text('Позвонить контакту'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'алеНА');
      await tester.pumpAndSettle();
      expect(find.text('Алёна'), findsOneWidget);
      expect(find.byTooltip('Аудиозвонок'), findsOneWidget);
      expect(find.bySemanticsLabel('Аудиозвонок'), findsOneWidget);
      owner.callSession = null;
      await tester.tap(find.byTooltip('Аудиозвонок'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Нет соединения с MAX'), findsOneWidget);
      expect(find.textContaining('веб-сессия'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'Unsupported platforms do not offer the mobile module or start a call',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: CallsListScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Android и iOS 15'), findsOneWidget);
      expect(find.byType(ModuleCheck), findsNothing);
      expect(find.text('Позвонить контакту'), findsNothing);
      await showMaxCall(
        tester.element(find.byType(CallsListScreen)),
        chat: const MaxChat(id: 2, title: 'Алёна', peerUserId: 2),
        video: false,
        launcher: () async => fail('Unsupported platform opened a call'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'letter rail jumps down a long list and search resets its scroll position',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsListProvider.overrideWith(_People.new)],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ContactsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Яна'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Перейти к Я'));
      await tester.pumpAndSettle();
      expect(find.text('Яна').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      for (final query in ['елКИН', '8 000 111 22 33']) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.text('Ёлкин').hitTestable(), findsOneWidget);
        expect(find.text('Яна'), findsNothing);
      }
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pumpAndSettle();
      expect(find.text('Борис 0').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Добавить контакт'));
      await tester.pumpAndSettle();
      expect(find.text('Импорт из адресной книги'), findsOneWidget);
      await tester.tap(find.text('Добавить по номеру'));
      await tester.pumpAndSettle();
      expect(find.text('Найти по номеру'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
