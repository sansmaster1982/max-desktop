import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

const _title = 'Тестовый чат';

class _Db extends Fake implements AppDatabase {
  MaxChat row = const MaxChat(id: 42, title: _title);

  @override
  Future<MaxChat?> chat(int id) async => row;

  @override
  Future<List<MaxChat>> chats({bool includeArchived = false}) async =>
      includeArchived || !row.isArchived ? [row] : [];

  @override
  Future<void> setChatFlag(
    int id, {
    bool? muted,
    bool? pinned,
    bool? archived,
  }) async {
    expect(id, row.id);
    row = row.copyWith(isMuted: muted, isPinned: pinned, isArchived: archived);
  }

  @override
  Future<List<MaxMessage>> messages(int chatId, {int limit = 200}) async {
    expect(chatId, row.id);
    return [
      for (var i = limit < 0 || limit > 250 ? 0 : 250 - limit; i < 250; i++)
        MaxMessage(
          id: i + 1,
          chatId: chatId,
          timeMs: 1000 + i,
          direction: MessageDirection.incoming,
          text: switch (i) {
            1 => 'Встреча (среда)',
            44 => 'AQE${'A' * 61}',
            45 => 'Скрытая подпись',
            _ => 'Реплика $i',
          },
          attaches:
              i == 45
                  ? const [
                    MaxAttach(
                      type: MaxAttachType.file,
                      fileName: 'private.DARKM',
                    ),
                  ]
                  : const [],
        ),
    ];
  }
}

class _Messages extends Fake implements MessagesRepository {
  _Messages(this.db);
  @override
  final _Db db;
  int syncs = 0;
  final sent = <(String, int?)>[];
  final finishFirst = Completer<void>();
  @override
  Future<void> sendTyping(int chatId, {bool active = true}) async {}

  @override
  Future<MaxMessage> sendText(
    int chatId,
    String text, {
    String? darkBinding,
    int? replyToId,
    String? replyToPreview,
  }) async {
    sent.add((text, replyToId));
    if (sent.length == 1) await finishFirst.future;
    return MaxMessage(
      chatId: chatId,
      text: text,
      timeMs: 2000,
      direction: MessageDirection.outgoing,
    );
  }

  @override
  Stream<int> get changedChats => const Stream.empty();

  @override
  bool hasEarlier(int chatId) => false;
  @override
  bool historyFailed(int chatId) => false;

  @override
  Future<List<MaxMessage>> localHistory(int chatId, {int limit = 200}) =>
      db.messages(chatId, limit: limit);

  @override
  Future<List<MaxMessage>> syncHistory(int chatId, {int count = 50}) async {
    syncs++;
    return [];
  }
}

class _Dark extends DarkChat {
  _Dark() : super(binding: () async => 'maxim_dm_v1_7_chat_42');

  bool _protected = false;
  @override
  bool get enabled => _protected;

  void protect() {
    _protected = true;
    notifyListeners();
  }
}

void main() {
  late _Db db;
  late _Messages messages;
  late _Dark dark;

  Future<void> open(WidgetTester tester, ThemeData theme) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    FlutterSecureStorage.setMockInitialValues({});
    db = _Db();
    messages = _Messages(db);
    dark = _Dark();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) async => db),
          messagesRepositoryProvider.overrideWith((ref) async => messages),
          connectionStateProvider.overrideWith((ref) => const Stream.empty()),
          darkChatProvider(42).overrideWith((ref) => dark),
        ],
        child: MaterialApp(theme: theme, home: const ChatScreen(chatId: 42)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Slow first reply consumes its quote once and queues second text separately',
    (tester) async {
      await open(tester, AppTheme.light());
      await tester.drag(find.text('Реплика 249'), const Offset(-125, 0));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      final field = find.byType(TextField);
      for (final message in ['один', 'два']) {
        await tester.enterText(field, message);
        await tester.pump();
        await tester.tap(find.byIcon(Icons.send));
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        await tester.pump();
      }
      expect(find.byTooltip('Отменить ответ'), findsNothing);
      expect(messages.sent, [('один', 250)]);
      await tester.enterText(field, 'три');
      messages.finishFirst.complete();
      await tester.pumpAndSettle();
      expect(messages.sent, [('один', 250), ('два', null)]);
      expect(tester.widget<TextField>(field).controller!.text, 'три');
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'Swipe quotes only a regular message, without removing the original',
    (tester) async {
      await open(tester, AppTheme.dark());
      final row = find.text('Реплика 249');
      await tester.drag(row, const Offset(-125, 0));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      await tester.tap(find.byTooltip('Отменить ответ'));
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      dark.protect();
      await tester.pumpAndSettle();
      await tester.drag(row, const Offset(-125, 0));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsNothing);
    },
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('Profile toggles update both the chat list and archived row', (
    tester,
  ) async {
    await open(tester, AppTheme.dark());
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ChatScreen)),
      listen: false,
    );
    await tap(tester, find.text(_title));
    await tap(tester, find.text('Уведомления'));
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    expect(scope.read(chatsListProvider).requireValue.single.isMuted, isTrue);
    await tap(tester, find.text('Закрепить чат'));
    expect(scope.read(chatsListProvider).requireValue.single.isPinned, isTrue);
    await tap(tester, find.text('Архивировать'));
    expect(scope.read(chatsListProvider).requireValue, isEmpty);
    expect(db.row.isArchived, isTrue);
    await tap(tester, find.text('Открепить чат'));
    await tap(tester, find.text('Уведомления'));
    await tap(tester, find.text('Вернуть из архива'));
    expect(
      scope.read(chatsListProvider).requireValue.single,
      const MaxChat(id: 42, title: _title),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Local search from profile jumps beyond 200 rows and excludes protected data',
    (tester) async {
      await open(tester, AppTheme.light());
      await tap(tester, find.text(_title));
      await tap(tester, find.text('Поиск'));
      for (final hidden in ['AQE', 'подпись', 'private']) {
        await tester.enterText(find.byType(TextField), hidden);
        await tester.pumpAndSettle();
        expect(find.text('Ничего не найдено'), findsOneWidget);
      }
      await tester.enterText(find.byType(TextField), '(СРЕДА)');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Встреча (среда)'));
      expect(find.text('Встреча (среда)').hitTestable(), findsOneWidget);
      expect(messages.syncs, 1);
      await tap(tester, find.byTooltip('К последним сообщениям'));
      expect(find.text('Реплика 249'), findsOneWidget);
      await tap(tester, find.byTooltip('Действия чата'));
      await tap(tester, find.text('Поиск в чате'));
      await tester.enterText(find.byType(TextField), 'Встреча');
      await tester.pumpAndSettle();
      expect(find.text('Встреча (среда)'), findsOneWidget);
      dark.protect();
      await tester.pumpAndSettle();
      expect(find.text('Поиск недоступен'), findsOneWidget);
      expect(find.text('Встреча (среда)'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
