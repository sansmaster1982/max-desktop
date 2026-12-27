import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

const _chat = MaxChat(id: 42, title: '👨‍👩‍👦 Семья и друзья', isGroup: true);

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [_chat];
}

class _History extends ChatHistoryController {
  @override
  Future<List<MaxMessage>> build(int chatId) async => [
    MaxMessage(
      id: 3,
      chatId: chatId,
      text: 'AQE${'A' * 61}',
      timeMs: 10000,
      direction: MessageDirection.outgoing,
    ),
  ];

  @override
  Future<void> loadOlder({int count = 50}) async {}
}

class _Chat extends DarkChat {
  _Chat() : super(binding: () async => 'maxim_dm_v1_1_chat_42');
  int reads = 0;

  @override
  Future<String?> reveal(
    String packet,
    Object revision,
    bool Function() visible,
  ) async {
    reads++;
    return 'Только в этом чате';
  }
}

class _PendingHistory extends _History {
  @override
  Future<List<MaxMessage>> build(int chatId) async => [
    MaxMessage(
      chatId: chatId,
      localId: 'one-local-row',
      text: 'AQE${'A' * 61}',
      timeMs: 10000,
      direction: MessageDirection.outgoing,
      status: MessageStatus.pending,
    ),
  ];

  void acknowledge() {
    state = AsyncData([
      state.requireValue.single.copyWith(id: 123, status: MessageStatus.sent),
    ]);
  }
}

class _RetryHistory extends ChatHistoryController {
  final retries = <(String, bool)>[];

  @override
  Future<List<MaxMessage>> build(int chatId) async => [
    for (final status in [MessageStatus.held, MessageStatus.failed])
      MaxMessage(
        localId: status.name,
        chatId: chatId,
        timeMs: status.index + 10000,
        text: status.name,
        direction: MessageDirection.outgoing,
        status: status,
      ),
  ];

  @override
  Future<void> loadOlder({int count = 50}) async {}

  @override
  Future<bool> retryFailed(String localId, {bool confirmHeld = false}) async {
    retries.add((localId, confirmHeld));
    return true;
  }
}

void main() {
  testWidgets('Server acknowledgement keeps a decrypted row mounted', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final dark = _Chat();
    await dark.ready;
    await tester.runAsync(() => dark.configure(dark.revision, 'тест'));
    final history = _PendingHistory();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsListProvider.overrideWith(_Chats.new),
          chatHistoryProvider.overrideWith(() => history),
          darkChatProvider(42).overrideWith((_) => dark),
        ],
        child: const MaterialApp(home: ChatScreen(chatId: 42)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Только в этом чате'), findsOneWidget);
    expect(dark.reads, 1);
    history.acknowledge();
    await tester.pumpAndSettle();
    expect(find.text('Только в этом чате'), findsOneWidget);
    expect(dark.reads, 1);
  });

  testWidgets('Held bubbles require their own explicit confirmation', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final dark = _Chat();
    await dark.ready;
    final history = _RetryHistory();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 590);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsListProvider.overrideWith(_Chats.new),
          chatHistoryProvider.overrideWith(() => history),
          darkChatProvider(42).overrideWith((_) => dark),
        ],
        child: const MaterialApp(home: ChatScreen(chatId: 42)),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Повторная отправка остановлена в Dark Message'),
      findsOneWidget,
    );
    await tester.tap(find.text('повторить'));
    await tester.pumpAndSettle();
    expect(history.retries, [('failed', false)]);
    await tester.tap(find.text('отправить…'));
    await tester.pumpAndSettle();
    expect(find.text('Отправить без шифрования?'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(history.retries, [('failed', false)]);
    await tester.tap(find.text('отправить…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отправить без шифрования'));
    await tester.pumpAndSettle();
    expect(history.retries, [('failed', false), ('held', true)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Group on a narrow screen clears protected text and actions on lock',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final dark = _Chat();
      await dark.ready;
      await tester.runAsync(() => dark.configure(dark.revision, 'пароль'));
      expect(dark.unlocked, isTrue);

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 560);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsListProvider.overrideWith(_Chats.new),
            chatHistoryProvider.overrideWith(_History.new),
            darkChatProvider(42).overrideWith((_) => dark),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Builder(
              builder:
                  (context) => TextButton(
                    onPressed:
                        () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder:
                                (_) => const ChatScreen(
                                  chatId: 42,
                                  title: _chatTitle,
                                ),
                          ),
                        ),
                    child: const Text('Открыть'),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(find.text('Группа'), findsOneWidget);
      expect(find.text('Только в этом чате'), findsOneWidget);
      expect(find.byTooltip('Расшифровано в Dark Message'), findsOneWidget);
      expect(find.text('был(а) недавно'), findsNothing);
      await tester.longPress(find.text('Только в этом чате'));
      await tester.pumpAndSettle();
      expect(find.text('Копировать шифртекст'), findsOneWidget);
      for (final label in ['Редактировать', 'Переслать', 'Ответить']) {
        expect(find.text(label), findsNothing);
      }
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      const draft = 'Первая\nВторая\nТретья\nЧетвёртая\nЧерновик';
      await tester.enterText(find.byType(TextField), draft);
      addTearDown(tester.view.resetViewInsets);
      for (final screen in [
        (const Size(320, 560), 252.0),
        (const Size(640, 360), 175.0),
        (const Size(320, 560), 0.0),
      ]) {
        tester.view.physicalSize = screen.$1;
        tester.view.viewInsets = FakeViewPadding(bottom: screen.$2);
        await tester.pumpAndSettle();
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, draft);
        final submit = find.byIcon(Icons.lock).hitTestable();
        expect(submit, findsOneWidget);
        expect(
          tester.getBottomRight(submit).dy,
          lessThanOrEqualTo(screen.$1.height - screen.$2),
        );
        expect(find.byTooltip('Заблокировать').hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byTooltip('Заблокировать'));
      await tester.pumpAndSettle();
      expect(find.text('Разблокировать чат'), findsOneWidget);
      expect(find.byTooltip('Расшифровано в Dark Message'), findsNothing);
      expect(find.text('Только в этом чате'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
      await tester.tap(find.text('Разблокировать чат'));
      await tester.pumpAndSettle();
      expect(find.text('Разблокировать'), findsOneWidget);
      expect(find.text('Выключить'), findsNothing);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(380, 650);
      await tester.pumpAndSettle();
      expect(find.text('👨‍👩‍👦'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

const _chatTitle = '👨‍👩‍👦 Семья и друзья';
