import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/contact_name.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/chat_folders.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/ui/screens/chats_list_screen.dart';
import 'package:maxim_messenger/ui/screens/main_shell.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(
      id: 1,
      title: 'Семья',
      unreadCount: 8,
      isGroup: true,
      lastMessagePreview: 'До встречи',
    ),
    MaxChat(
      id: 2,
      title: 'Город',
      isGroup: true,
      isChannel: true,
      unreadCount: 2,
      isMuted: true,
    ),
    MaxChat(id: 3, title: 'Семён', peerUserId: 4, isPinned: true),
    MaxChat(id: 4, title: 'Скрытый', isHidden: true, unreadCount: 9),
  ];
}

void main() {
  testWidgets('The four mobile tabs respond to the icon and the whole row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(384, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 2;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: StatefulBuilder(
          builder:
              (_, refresh) => Scaffold(
                bottomNavigationBar: MaxNavigation(
                  index: selected,
                  unreadChats: 134,
                  onSelect: (index) => refresh(() => selected = index),
                ),
              ),
        ),
      ),
    );
    expect(find.text('Цифровой ID'), findsNothing);
    expect(find.text('99+'), findsOneWidget);
    const titles = ['Контакты', 'Звонки', 'Чаты', 'Настройки'];
    for (final (i, title) in titles.indexed) {
      final label = find.text(title);
      final target = find.ancestor(of: label, matching: find.byType(InkWell));
      final rect = tester.getRect(target);
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.center.dx, closeTo(57 + i * 90, 0.1));
      await tester.tapAt(Offset(rect.center.dx, rect.top + 18));
      await tester.pumpAndSettle();
      expect(selected, i);
      expect(tester.widget<Text>(label).style?.color, MaxColors.primary);
    }
    await tester.tap(find.text('Звонки'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });

  test('Channel storage and avatar origins', () {
    const c = MaxChat(id: 5, isChannel: true, isGroup: true, serverChatId: 5);
    expect(
      MaxChat.fromDbRow(c.toMap()).copyWith(title: 'Канал').isChannel,
      isTrue,
    );
    expect(
      displayAvatarUrl({'baseUrl': 'https://i.oneme.ru/a'}),
      'https://i.oneme.ru/a',
    );
    expect(
      displayAvatarUrl({'avatar': 'https://i.oneme.ru.invalid/a'}),
      isNull,
    );
    expect(displayAvatarUrl({'avatar': 'file:///path'}), isNull);
  });
  for (final dark in [true, false]) {
    testWidgets('Chat tabs, unread count and folder selection, dark=$dark', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(dark ? 384 : 320, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var index = 2;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsListProvider.overrideWith(_Chats.new),
            chatFoldersProvider.overrideWithValue([
              const ChatFolder(id: 'p', name: 'Мои', chatIds: {3, 4}),
            ]),
            connectionStateProvider.overrideWith(
              (_) => Stream.value(MaxConnectionState.connected),
            ),
          ],
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
              body: const ChatsListScreen(),
              bottomNavigationBar: MaxNavigation(
                index: index,
                unreadChats: 2,
                onSelect: (i) => index = i,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Скрытый'), findsNothing);
      expect(find.text('Семён'), findsOneWidget);
      if (dark) {
        await tester.tap(find.byTooltip('Закреплённые чаты'));
        await tester.pumpAndSettle();
        expect(find.text('Закреплённые чаты'), findsOneWidget);
        expect(find.text('Семён'), findsNWidgets(2));
        expect(find.text('Семья'), findsOneWidget);
        Navigator.of(tester.element(find.text('Закреплённые чаты'))).pop();
        await tester.pumpAndSettle();
      }
      await tester.fling(find.text('Семья'), const Offset(-120, 0), 600);
      await tester.pumpAndSettle();
      expect(find.text('Семён'), findsNothing);
      await tester.fling(find.text('Семья'), const Offset(110, 0), 650);
      await tester.pumpAndSettle();
      expect(find.text('Семён'), findsOneWidget);
      for (final tab in ['unread', 'channels']) {
        final badge = find.byKey(ValueKey('unread-$tab'));
        expect(tester.getSize(badge).height, inInclusiveRange(20, 24));
      }
      await tester.tap(find.text('Каналы'));
      await tester.pumpAndSettle();
      expect(find.text('Город'), findsOneWidget);
      expect(find.text('Семья'), findsNothing);
      await tester.tap(find.text('Новые'));
      await tester.pumpAndSettle();
      expect(find.text('Семья'), findsOneWidget);
      expect(find.text('Семён'), findsNothing);
      // On a narrow screen the folder starts outside the horizontal viewport.
      await tester.drag(find.text('Каналы'), const Offset(-145, 0));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Мои'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Мои'));
      await tester.pumpAndSettle();
      expect(find.text('Семён'), findsOneWidget);
      expect(find.text('Город'), findsNothing);
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'СЕМЕН');
      await tester.pumpAndSettle();
      expect(find.text('Семён'), findsOneWidget);
      await tester.tap(find.text('Звонки'));
      expect(index, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
