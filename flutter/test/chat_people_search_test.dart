import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/contacts_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/chats_list_screen.dart';
import 'package:maxim_messenger/ui/screens/contacts_screen.dart';
import 'package:maxim_messenger/ui/screens/desktop_pane.dart';

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(
      id: 20,
      title: 'Соседи',
      isGroup: true,
      lastMessagePreview: 'Алёна',
    ),
    MaxChat(id: 2, title: 'Собеседник', peerUserId: 10),
    MaxChat(id: 3, title: 'Скрыт', peerUserId: 30, isHidden: true),
    MaxChat(id: 4, title: 'Архив', peerUserId: 40, isArchived: true),
  ];
}

class _People extends ContactsListController {
  @override
  Future<List<MaxContact>> build() async => const [
    MaxContact(id: 10, name: 'Алёна Первая'),
    // The peer has the same numeric ID as an unrelated existing group.
    MaxContact(id: 20, name: 'Алёна Вторая', phone: '+70000000020'),
    MaxContact(id: 30, name: 'Алёна Третья'),
    MaxContact(id: 40, name: 'Алёна Четвёртая'),
  ];
}

class _Directory implements ContactsRepository {
  final names = <String>[];
  final phones = <String>[];

  @override
  Future<List<MaxContact>> searchPeople(String query) async {
    names.add(query);
    return const [MaxContact(id: 240, name: 'Алёна Пятая')];
  }

  @override
  Future<MaxContact> findByPhone(String phone) async {
    phones.add(phone);
    return MaxContact(id: 240, phone: phone, name: 'Друг');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Dialogs implements ChatsRepository {
  final peers = <int>[];
  Completer<int>? opening;

  @override
  Future<int> localIdForPeer(int peerUserId, {String? displayName}) async {
    peers.add(peerUserId);
    return opening?.future ?? Future.value(900);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Search {
  final directory = _Directory();
  final dialogs = _Dialogs();
  final selected = <(int, String?)>[];
  late ProviderContainer scope;

  Future<void> start(WidgetTester tester, {bool desktop = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize =
        desktop ? const Size(940, 670) : const Size(360, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsListProvider.overrideWith(_Chats.new),
          contactsListProvider.overrideWith(_People.new),
          chatsRepositoryProvider.overrideWith((ref) async => dialogs),
          contactsRepositoryProvider.overrideWith((ref) async => directory),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(MaxConnectionState.connected),
          ),
        ],
        child: MaterialApp(
          home:
              desktop
                  ? DesktopPane(
                    selectedChat: null,
                    filter: 'all',
                    searchRequest: 0,
                    newChat: () {},
                    selectChat: (id, title) => selected.add((id, title)),
                    selectFilter: (_) {},
                    child: const Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(width: 285, child: ChatsListScreen()),
                    ),
                  )
                  : const ChatsListScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    scope = ProviderScope.containerOf(
      tester.element(find.byType(ChatsListScreen)),
      listen: false,
    );
    if (!desktop) {
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
    }
  }
}

void main() {
  testWidgets(
    'Chat and message matches never hide local people or explicit directory search',
    (tester) async {
      final search = _Search();
      await search.start(tester);
      await tester.enterText(find.byType(TextField), 'Алёна');
      await tester.pumpAndSettle();
      expect(find.text('Собеседник'), findsOneWidget);
      expect(find.text('Соседи'), findsOneWidget);
      expect(find.text('Алёна Вторая'), findsOneWidget);
      expect(find.text('Алёна Первая'), findsNothing);
      expect(find.text('Алёна Третья'), findsNothing);
      expect(find.text('Алёна Четвёртая'), findsNothing);
      expect(search.directory.names, isEmpty);
      expect(search.directory.phones, isEmpty);
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(find.byType(ContactsScreen), findsOneWidget);
      expect(search.directory.names, ['Алёна']);
      expect(find.text('Алёна Пятая'), findsOneWidget);
      expect(search.directory.phones, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Алёна Вторая'), findsOneWidget);
      expect(search.directory.names, hasLength(1));
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Incomplete phone stays local and a complete phone needs one explicit tap',
    (tester) async {
      final search = _Search();
      await search.start(tester);
      await tester.enterText(find.byType(TextField), '8 (000) 000');
      await tester.pumpAndSettle();
      expect(find.text('Найти человека в MAX'), findsNothing);
      expect(find.text('Искать в контактах'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '8 (000) 000-00-19');
      await tester.pumpAndSettle();
      expect(search.directory.phones, isEmpty);
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(search.directory.names, isEmpty);
      expect(search.directory.phones, ['+70000000019']);
      expect(find.text('Друг'), findsOneWidget);
      expect(search.dialogs.peers, isEmpty);
    },
  );

  testWidgets(
    'Desktop phone search opens a single contact dialog by its local ID',
    (tester) async {
      final search = _Search();
      await search.start(tester, desktop: true);
      await tester.enterText(find.byType(TextField), '8 (000) 000-00-20');
      await tester.pumpAndSettle();
      expect(search.directory.phones, isEmpty);
      search.dialogs.opening = Completer();
      await tester.tap(find.text('Алёна Вторая'));
      await tester.tap(find.text('Алёна Вторая'));
      await tester.pump();
      expect(search.dialogs.peers, [20]);
      search.dialogs.opening!.complete(900);
      await tester.pumpAndSettle();
      expect(search.scope.read(dialogPeerHintProvider(900)), 20);
      expect(search.selected, [(900, 'Алёна Вторая')]);
      expect(search.directory.phones, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Desktop selection closes directory and opens the right pane',
    (tester) async {
      final search = _Search();
      await search.start(tester, desktop: true);
      await tester.enterText(find.byType(TextField), 'Алёна');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(search.directory.names, ['Алёна']);
      await tester.tap(find.text('Алёна Пятая'));
      await tester.pumpAndSettle();
      expect(find.byType(ContactsScreen), findsNothing);
      expect(search.dialogs.peers, [240]);
      expect(search.scope.read(dialogPeerHintProvider(900)), 240);
      expect(search.selected, [(900, 'Алёна Пятая')]);
      expect(find.text('Алёна Вторая'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'A conflicting dialog hint cannot redirect a contact to another person',
    (tester) async {
      final search = _Search();
      await search.start(tester, desktop: true);
      search.scope.read(dialogPeerHintProvider(900).notifier).state = 99;
      await tester.enterText(find.byType(TextField), 'Вторая');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Алёна Вторая'));
      await tester.pumpAndSettle();
      expect(search.dialogs.peers, [20]);
      expect(search.scope.read(dialogPeerHintProvider(900)), 99);
      expect(search.selected, isEmpty);
      expect(
        find.text('Не удалось определить диалог с этим контактом.'),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
