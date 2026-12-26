import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/contact_name.dart';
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

const _people = [
  MaxContact(id: 25, name: 'Алёна   Иванова', phone: '+7 (000) 000-00-01'),
  MaxContact(id: 33, name: 'Дарья', phone: '80000000002'),
];

class _People extends ContactsListController {
  @override
  Future<List<MaxContact>> build() async => _people;
}

class _Ambiguous implements ChatsRepository {
  int? lastPeer;
  @override
  Future<int> localIdForPeer(int peerUserId, {String? displayName}) async {
    lastPeer = peerUserId;
    throw StateError('Ambiguous recipient');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Contacts implements AppDatabase {
  MaxContact? saved;

  @override
  Future<List<MaxContact>> contacts() async => [
    ..._people,
    if (saved != null) saved!,
  ];

  @override
  Future<MaxContact?> contact(int id) async => null;

  @override
  Future<void> upsertContact(MaxContact c, {bool clearAvatar = false}) async {
    saved = c;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lookup implements MaxClient {
  @override
  final Object callSession = Object();

  String? requested;
  Map<String, dynamic> reply = {};
  int calls = 0;
  Completer<Map<String, dynamic>>? pending;
  @override
  Future<Map<String, dynamic>> findContactByPhone(String phone) async {
    calls++;
    requested = phone;
    if (pending != null) return pending!.future;
    return reply;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 1, title: 'Мой собеседник', peerUserId: 25),
    MaxChat(id: 2, title: 'Архивный', peerUserId: 25, isArchived: true),
    MaxChat(id: 3, title: 'Скрытый', peerUserId: 25, isHidden: true),
    MaxChat(id: 4, title: 'Группа', peerUserId: 25, isGroup: true),
  ];
}

Future<void> _searchScreen(WidgetTester tester, _Lookup client) async {
  final repo = ContactsRepository(client: client, db: _Contacts());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [contactsRepositoryProvider.overrideWith((ref) async => repo)],
      child: const MaterialApp(home: ContactsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Поиск'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Address book lookup stays local until MAX search is requested', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const channel = MethodChannel('maxim/phonebook');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return [
        {'name': 'Тестовая Анна', 'number': '8 000 000 00 03'},
        {'name': 'Тестовая Анна', 'number': '+7 (000) 000-00-03'},
      ];
    });
    try {
      final client = _Lookup()..reply = {'id': 45, 'name': 'Тестовая Анна'};
      await _searchScreen(tester, client);
      await tester.enterText(find.byType(TextField), 'Тестовая');
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(find.text('Искать в телефоне'));
      await tester.pumpAndSettle();
      expect(calls.single.arguments, {'phone': false, 'query': 'Тестовая'});
      expect(find.text('Тестовая Анна'), findsOneWidget);
      await tester.tap(find.text('Тестовая Анна'));
      await tester.pumpAndSettle();
      expect(client.calls, 0);
      expect(find.text('В телефоне · Тестовая Анна'), findsOneWidget);
      await tester.tap(find.text('Найти в MAX'));
      await tester.pumpAndSettle();
      expect(client.requested, '+70000000003');
      expect(client.calls, 1);
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });
  test(
    'Pasted numbers and reversed names match only the intended local contact',
    () {
      for (final query in [
        'ИВАНОВА Алёна',
        'иван\u00a0  ален',
        'Ива\u200bнова',
        'tel:+7\u202f(000)\u00a0000−00‑01',
        '\u200e＋7 (000) 000\u00ad00-01\u200f',
        '000 000 00 01',
      ]) {
        expect(filterContacts(_people, query), [_people.first], reason: query);
      }
      expect(filterContacts(_people, '8 (000) 000-00'), _people);
      expect(
        contactPhone('tel:\u200e+7\u202f(000)\u00a0000−00‑01'),
        '+70000000001',
      );
      expect(contactPhone('тел. 8 000 000 00 01 Иванова'), isNull);
      expect(contactPhone('tel:+70000000001;ext=11'), isNull);
      expect(contactPhone('+70000000001 +70000000002'), isNull);
      expect(contactPhone('8 000 000 00'), isNull);
      expect(filterContacts(_people, '+80000000001'), isEmpty);
    },
  );

  testWidgets(
    'Pasting stays local, explicit lookup saves and keeps the match visible',
    (tester) async {
      final client =
          _Lookup()
            ..reply = {'id': 46, 'firstName': 'Юлия', 'lastName': 'Тестова'};
      await _searchScreen(tester, client);
      for (final query in ['Иванова', '8 (000) 12', '8 (000) 000 00 01']) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.text('Найти в MAX'), findsNothing);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(client.calls, 0);
      }
      await tester.enterText(
        find.byType(TextField),
        '\u200e8 (000) 000‑00‑03\u200f',
      );
      await tester.pumpAndSettle();
      expect(client.calls, 0);
      await tester.tap(find.text('Найти в MAX'));
      await tester.pumpAndSettle();
      expect(client.calls, 1);
      expect(client.requested, '+70000000003');
      expect(find.text('Юлия Тестова'), findsOneWidget);
      expect(find.text('Дарья'), findsNothing);
      await tester.enterText(find.byType(TextField), 'ТЕСТОВА ЮЛ');
      await tester.pumpAndSettle();
      expect(find.text('Юлия Тестова'), findsOneWidget);
      expect(client.calls, 1);
    },
  );

  testWidgets(
    'Manual lookup preserves partial input and accepts a complete pasted number',
    (tester) async {
      final client = _Lookup()..reply = {'id': 46, 'name': 'Тестова'};
      await _searchScreen(tester, client);
      await tester.enterText(find.byType(TextField), '8 (000) 12');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить по номеру'));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field).controller!.text, '8 (000) 12');
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Найти'))
            .onPressed,
        isNull,
      );
      await tester.enterText(field, 'tel:8 (000) 123-00-03');
      await tester.pumpAndSettle();
      expect(client.calls, 0);
      await tester.tap(find.text('Найти'));
      await tester.pumpAndSettle();
      expect(client.calls, 1);
      expect(client.requested, '+70001230003');
      expect(find.text('Тестова'), findsOneWidget);
    },
  );

  testWidgets('A late result cannot override a newer local search', (
    tester,
  ) async {
    final client = _Lookup()..pending = Completer();
    await _searchScreen(tester, client);
    await tester.enterText(find.byType(TextField), '+70000000003');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Найти в MAX'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Иванова');
    await tester.pumpAndSettle();
    client.pending!.complete({'id': 46, 'name': 'Тестова'});
    await tester.pumpAndSettle();
    expect(find.text('Тестова'), findsNothing);
    expect(find.text('Алёна   Иванова'), findsOneWidget);
  });

  testWidgets(
    'Keyboard lookup runs once and distinguishes a MAX miss from a local miss',
    (tester) async {
      final client = _Lookup()..pending = Completer();
      await _searchScreen(tester, client);
      await tester.enterText(find.byType(TextField), '8 (000) 000-00-03');
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.tap(find.text('Поиск в MAX…'));
      expect(client.calls, 1);
      client.pending!.completeError(const MaxError('contact.not.found'));
      await tester.pumpAndSettle();
      expect(find.textContaining('настройками приватности'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Иванова');
      await tester.pumpAndSettle();
      expect(find.textContaining('настройками приватности'), findsNothing);
      expect(find.text('Алёна   Иванова'), findsOneWidget);
    },
  );

  testWidgets(
    'Chat search matches visible peers and passes missing phone to contacts',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsListProvider.overrideWith(_Chats.new),
            contactsListProvider.overrideWith(_People.new),
            connectionStateProvider.overrideWith(
              (ref) => Stream.value(MaxConnectionState.connected),
            ),
          ],
          child: const MaterialApp(home: ChatsListScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      for (final query in ['иванова', '8 (000) 000-00-01']) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.text('Мой собеседник'), findsOneWidget);
        for (final title in ['Скрытый', 'Архивный', 'Группа']) {
          expect(find.text(title), findsNothing);
        }
      }
      await tester.enterText(find.byType(TextField), '8 (000) 000-00-03');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Искать в контактах'));
      await tester.pumpAndSettle();
      expect(find.text('8 (000) 000-00-03'), findsOneWidget);
      expect(find.text('Найти в MAX'), findsOneWidget);
    },
  );

  test('Local contact filter handles Cyrillic, spaces and phone variants', () {
    for (final query in [
      'алена ИВАН',
      'АЛЁНА',
      '8 000 000 00 01',
      '+7 (000) 000-00-01',
      '00-01',
    ]) {
      expect(filterContacts(_people, query), [_people.first]);
    }
    expect(filterContacts(_people, '+70000000002'), [_people.last]);
    expect(filterContacts(_people, '+7 (000) 000-00-03'), isEmpty);
    expect(filterContacts(_people, 'нет 01'), isEmpty);
    expect(contactPhone('+81 000 000 000'), '+81000000000');
    expect(contactPhone('+7 (000) 123'), isNull);
  });

  test(
    'Contact name uses an unambiguous saved alias and ignores malformed fields',
    () {
      final data = {
        'name': 'Профиль',
        'names': [
          {'type': 'ONEME', 'name': 'Профиль'},
          {'type': 'CUSTOM', 'firstName': 'Моя', 'lastName': 'семья'},
        ],
      };
      expect(displayContactName(data), 'Профиль');
      expect(displayContactName({...data, 'flags': 512}), 'Моя семья');
      expect(
        displayContactName({
          'names': [
            {'type': 'CUSTOM', 'name': []},
            {'firstName': 'Алена'},
          ],
        }),
        'Алена',
      );
      expect(
        displayContactName({
          'name': {},
          'names': [
            {'firstName': 7},
          ],
        }),
        isNull,
      );
    },
  );

  test(
    'Explicit lookup rejects partial numbers and inconsistent identities',
    () async {
      final db = _Contacts();
      final client = _Lookup();
      final repo = ContactsRepository(client: client, db: db);
      await expectLater(repo.findByPhone('8 (000) 1'), throwsFormatException);
      expect(client.requested, isNull);
      client.reply = {'id': 25, 'phone': '70000000002'};
      await expectLater(repo.findByPhone('8 000 000 00 01'), throwsStateError);
      expect(client.requested, '+70000000001');
      expect(db.saved, isNull);
      client.reply = {'id': 25, 'phone': '70000000001', 'name': 'Алёна'};
      await repo.findByPhone('8 000 000 00 01');
      expect(db.saved?.id, 25);
      expect(db.saved?.phone, '+70000000001');
    },
  );

  testWidgets(
    'A second contacts screen has independent filtering and blocks ambiguous navigation',
    (tester) async {
      final chats = _Ambiguous();
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contactsListProvider.overrideWith(_People.new),
            chatsRepositoryProvider.overrideWith((ref) async => chats),
          ],
          child: MaterialApp(navigatorKey: nav, home: const ContactsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'алена');
      await tester.pumpAndSettle();
      expect(find.text('Дарья'), findsNothing);
      nav.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const ContactsScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Дарья'), findsOneWidget);
      await tester.tap(find.text('Дарья'));
      await tester.pumpAndSettle();
      expect(chats.lastPeer, 33);
      expect(
        find.textContaining('Не удалось определить диалог'),
        findsOneWidget,
      );
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Дарья'), findsNothing);
    },
  );
}
