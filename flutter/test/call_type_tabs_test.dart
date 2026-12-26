import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/call_history.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/calls_list_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Owner extends Fake implements MaxClient {
  @override
  int get myProfileId => 1;
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 2, title: 'Лена', peerUserId: 2),
    MaxChat(id: 3, title: 'Артём', peerUserId: 3),
    MaxChat(id: 4, title: 'Архивный', peerUserId: 4, isArchived: true),
  ];
}

class _History extends CallHistory {
  @override
  Future<List<OutgoingCall>> build() async => [
    for (int id = 2; id <= 4; id++)
      (peerId: id, video: id != 2, started: DateTime(2026, 1, 1)),
  ];
}

void main() {
  testWidgets('Call type filters stay local and survive a name search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(_Owner()),
          chatsListProvider.overrideWith(_Chats.new),
          callHistoryProvider.overrideWith(_History.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const CallsListScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Лена'), findsOneWidget);
    expect(find.text('Артём'), findsOneWidget);
    expect(find.text('Архивный'), findsNothing);
    await tester.tap(find.text('Аудио'));
    await tester.pumpAndSettle();
    expect(find.text('Лена'), findsOneWidget);
    expect(find.text('Артём'), findsNothing);
    await tester.tap(find.text('Видео'));
    await tester.pumpAndSettle();
    expect(find.text('Лена'), findsNothing);
    expect(find.text('Артём'), findsOneWidget);
    expect(find.text('Архивный'), findsNothing);
    await tester.tap(find.byTooltip('Меню звонков'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Поиск'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'лена');
    await tester.pumpAndSettle();
    expect(find.textContaining('Аудио · '), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.text('Лена'), findsNothing);
    expect(find.text('Артём'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
