import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/state/chat_folders.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/screens/main_shell.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Chats extends ChatsListController {
  @override
  Future<void> markRead(int chatId) async {}

  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(
      id: 1,
      title: 'Мастерская',
      isGroup: true,
      lastMessagePreview: 'До встречи',
    ),
    MaxChat(
      id: 2,
      title: 'Семья',
      isGroup: true,
      lastMessagePreview: 'Будем в пять',
      unreadCount: 3,
    ),
    MaxChat(
      id: 3,
      title: 'Новости',
      isGroup: true,
      isChannel: true,
      lastMessagePreview: 'Афиша',
    ),
    MaxChat(id: 4, title: 'Скрытый', isHidden: true, unreadCount: 1),
  ];
}

class _History extends ChatHistoryController {
  final sent = <(String, int?)>[];
  @override
  Future<List<MaxMessage>> build(int chatId) async => [
    MaxMessage(
      id: 91,
      chatId: chatId,
      text: 'Встретимся у входа?',
      timeMs: 2000,
      direction: MessageDirection.incoming,
    ),
    MaxMessage(
      id: 93,
      chatId: chatId,
      text: 'Подойду к пяти',
      timeMs: 3000,
      direction: MessageDirection.outgoing,
    ),
  ];
  @override
  Future<void> loadOlder({int count = 50}) async {}
  @override
  Future<void> sendTyping(bool active) async {}
  @override
  Future<void> send(
    String text, {
    required Object revision,
    int? replyToId,
    String? replyToPreview,
    bool forwarding = false,
  }) async {
    sent.add((text, replyToId));
  }
}

final _windows = TargetPlatformVariant.only(TargetPlatform.windows);
final _composer = find.descendant(
  of: find.byType(ChatInput),
  matching: find.byType(TextField),
);
final _search = find.byKey(const ValueKey('desktopSearch'));

Future<void> _key(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(key);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pumpAndSettle();
}

Future<void> _open(WidgetTester t, {bool small = false}) async {
  FlutterSecureStorage.setMockInitialValues({});
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = small ? const Size(900, 570) : const Size(1300, 810);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        chatsListProvider.overrideWith(_Chats.new),
        chatHistoryProvider.overrideWith(_History.new),
        darkChatProvider.overrideWith(
          (_, id) => DarkChat(binding: () async => 'maxim_dm_v1_18_chat_$id'),
        ),
        chatFoldersProvider.overrideWithValue([
          const ChatFolder(id: 'p', name: 'Команда', chatIds: {1}),
        ]),
        connectionStateProvider.overrideWith(
          (_) => Stream.value(MaxConnectionState.connected),
        ),
      ],
      child: MaterialApp(
        theme: small ? AppTheme.light() : AppTheme.dark(),
        home: const MainShell(),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'Desktop right-click opens actions for the intended message',
    (t) async {
      await _open(t);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      final gesture = await t.startGesture(
        t.getCenter(find.text('Встретимся у входа?')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await t.pumpAndSettle();
      expect(find.text('Переслать'), findsOneWidget);
      expect(find.text('Редактировать'), findsNothing);
      await t.tap(find.text('Ответить'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: _windows,
  );

  testWidgets(
    'Protection mode discards draft and disables quote and local search',
    (t) async {
      await _open(t);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      await t.enterText(_composer, 'обычный черновик');
      final dark = ProviderScope.containerOf(
        t.element(_composer),
        listen: false,
      ).read(darkChatProvider(1));
      await t.runAsync(() => dark.configure(dark.revision, 'test-only'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_composer).controller!.text, isEmpty);
      await t.enterText(_composer, 'приватный текст');
      await _key(t, LogicalKeyboardKey.keyR);
      expect(find.byTooltip('Отменить ответ'), findsNothing);
      await _key(t, LogicalKeyboardKey.keyF);
      expect(_composer, findsOneWidget);
      await t.tap(find.text('Семья'));
      await t.pumpAndSettle();
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_composer).controller!.text, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: _windows,
  );
  testWidgets(
    'Windows filters, resize handle, focused search and dual pane',
    (t) async {
      await _open(t, small: true);
      expect(find.text('Скрытый'), findsNothing);
      expect(_search, findsOneWidget);
      await t.tap(find.text('Новые').first);
      await t.pumpAndSettle();
      expect(find.text('Мастерская'), findsNothing);
      expect(find.text('Семья'), findsOneWidget);
      await t.tap(find.text('Команда').first);
      await t.pumpAndSettle();
      expect(find.text('Семья'), findsNothing);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(
        t.getTopLeft(find.byType(ChatScreen)).dx,
        greaterThan(t.getTopRight(_search).dx),
      );
      final before = t.getSize(_search).width;
      final split =
          t.getTopLeft(find.byType(ChatScreen)) + const Offset(-3, 250);
      await t.dragFrom(split, const Offset(48, 0));
      await t.pumpAndSettle();
      expect(t.getSize(_search).width, greaterThan(before));
      await _key(t, LogicalKeyboardKey.keyK);
      expect(t.widget<TextField>(_search).focusNode!.hasFocus, isTrue);
      expect(find.text('Семья'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: _windows,
  );
  testWidgets(
    'Default Windows Enter sends exactly once in ordinary and protected chats',
    (t) async {
      await _open(t);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      final scope = ProviderScope.containerOf(
        t.element(_composer),
        listen: false,
      );
      final history = scope.read(chatHistoryProvider(1).notifier) as _History;
      final dark = scope.read(darkChatProvider(1));
      for (final protect in [false, true]) {
        if (protect) {
          await t.runAsync(() => dark.configure(dark.revision, 'test-only'));
          await t.pumpAndSettle();
        }
        expect(t.widget<ChatInput>(find.byType(ChatInput)).protected, protect);
        final field = t.widget<TextField>(_composer);
        await t.enterText(_composer, 'раз два');
        field.controller!.selection = const TextSelection(
          baseOffset: 4,
          extentOffset: 3,
        );
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        expect(field.controller!.text, 'раз\nдва');
        expect(field.controller!.selection.baseOffset, 4);
        expect(history.sent, isEmpty);
        await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
        expect(field.controller!.text, isEmpty);
        expect(field.focusNode!.hasFocus, isTrue);
        await t.enterText(_composer, 'ещё');
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
        await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
        expect(field.controller!.text, 'ещё');
        // The Windows simulator maps both Enter keys to VK_RETURN.
        await t.sendKeyEvent(
          LogicalKeyboardKey.enter,
          physicalKey: PhysicalKeyboardKey.numpadEnter,
        );
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(history.sent, [('раз\nдва', null), ('ещё', null)]);
        expect(field.controller!.text, isEmpty);
        history.sent.clear();
      }
      expect(t.takeException(), isNull);
    },
    variant: _windows,
  );

  testWidgets(
    'Windows drafts are per conversation and clear after Ctrl+Enter',
    (t) async {
      await _open(t);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      await t.enterText(_composer, 'Текст для первого чата');
      await t.tap(find.text('Семья'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_composer).controller!.text, isEmpty);
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(_composer).controller!.text,
        'Текст для первого чата',
      );
      await t.tap(_composer);
      await _key(t, LogicalKeyboardKey.keyR);
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      await _key(t, LogicalKeyboardKey.enter);
      final container = ProviderScope.containerOf(
        t.element(_composer),
        listen: false,
      );
      final history =
          container.read(chatHistoryProvider(1).notifier) as _History;
      expect(history.sent, [('Текст для первого чата', 93)]);
      await t.tap(find.text('Семья'));
      await t.pumpAndSettle();
      await t.tap(find.text('Мастерская'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_composer).controller!.text, isEmpty);
      await t.tap(_composer);
      await _key(t, LogicalKeyboardKey.keyF);
      expect(find.byType(ChatInput), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _windows,
  );
}
