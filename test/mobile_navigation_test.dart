import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/ui/screens/calls_list_screen.dart';
import 'package:maxim_messenger/ui/screens/chats_list_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [
    const MaxChat(id: 10, title: 'Работа', unreadCount: 2),
    MaxChat(id: 11, title: 'Семья', lastMessagePreview: 'AQE${"a" * 80}'),
  ];
}

void main() {
  testWidgets('Calls stay inside MAXIM and require explicit confirmation', (
    tester,
  ) async {
    var launched = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return TextButton(
                  onPressed:
                      () => showMaxCall(
                        context,
                        chat: const MaxChat(id: 11, title: 'Я', peerUserId: 32),
                        video: true,
                        launcher: () async {
                          launched++;
                          return 'Готово';
                        },
                      ),
                  child: const Text('Камера'),
                );
              },
            ),
          ),
        ),
      ),
    );
    for (final choice in ['Отмена', 'Позвонить']) {
      await tester.tap(find.text('Камера'));
      await tester.pumpAndSettle();
      expect(find.textContaining('без защиты Dark Message'), findsOneWidget);
      expect(find.textContaining('«Я»'), findsOneWidget);
      expect(find.text('Видеозвонок в MAXIM'), findsOneWidget);
      expect(launched, 0);
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(launched, choice == 'Отмена' ? 0 : 1);
    }
  });

  testWidgets(
    'Chats filter, private preview, search and opening the local archive',
    (tester) async {
      tester.view.physicalSize = const Size(340, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsListProvider.overrideWith(_Chats.new),
            connectionStateProvider.overrideWith(
              (ref) => Stream.value(MaxConnectionState.connected),
            ),
            archivedChatsProvider.overrideWith(
              (ref) async => [
                const MaxChat(id: 13, title: 'Старый чат', isArchived: true),
              ],
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ChatsListScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('AQE'), findsNothing);
      expect(find.textContaining('Dark Message'), findsOneWidget);
      await tester.tap(find.byTooltip('Только непрочитанные'));
      await tester.pumpAndSettle();
      expect(find.text('Работа'), findsOneWidget);
      expect(find.text('Семья'), findsNothing);
      await tester.tap(find.byTooltip('Все чаты'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Сем');
      await tester.pumpAndSettle();
      expect(find.text('Семья'), findsOneWidget);
      expect(find.text('Работа'), findsNothing);
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pumpAndSettle();
      expect(find.text('Работа'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Архив'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Архив'));
      await tester.pumpAndSettle();
      expect(find.text('Старый чат'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
