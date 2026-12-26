import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/state/contacts_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/blocked_contacts_screen.dart';

Map<String, Object> _row(int id, {bool blocked = true}) => {
  'id': id,
  'updateTime': 120,
  'names': [
    {'name': 'Имя $id', 'type': 'ONEME'},
  ],
  if (blocked) 'status': 'BLOCKED',
};

class _Contacts extends ContactsListController {
  @override
  Future<List<MaxContact>> build() async => const [
    MaxContact(id: 1, name: 'Я'),
    MaxContact(id: 2, name: 'Уже в списке'),
    MaxContact(id: 3, name: 'Имя 3'),
  ];
}

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 1;
  @override
  Object callSession = Object();
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();
  final blocked = <int>{2};
  final writes = <Map>[];
  final requests = <int>[];
  List? page;
  bool stale = false,
      drop = false,
      mismatch = false,
      invalid = false,
      newLogin = false;
  Completer<void>? barrier;

  Future<MaxFrame> _reply(int opcode, Map args) async {
    requests.add(opcode);
    Object data;
    switch (opcode) {
      case 36:
        expect(args, {'status': 'BLOCKED', 'from': 0, 'count': 100});
        data = {'contacts': page ?? blocked.map((id) => _row(id)).toList()};
      case 32:
        await barrier?.future;
        final id = (args['contactIds'] as List).single as int;
        data = {
          'contacts': [_row(id, blocked: blocked.contains(id))],
        };
        if (newLogin) callSession = Object();
      case 34:
        writes.add(args);
        if (drop) throw const MaxTimeout('private response');
        final id = args['contactId'] as int;
        if (!stale) {
          if (args['action'] == 'UNBLOCK') {
            blocked.remove(id);
          } else {
            blocked.add(id);
          }
        }
        data = mismatch ? {'contact': _row(11)} : <String, Object>{};
      default:
        throw StateError('Unexpected operation');
    }
    return MaxFrame(
      cmd: invalid ? 3 : 1,
      seq: 1,
      opcode: opcode,
      body: Uint8List(0),
      decoded: data,
    );
  }

  late final api = AccountBlocklist(this, (session, opcode, args) {
    expect(session, same(callSession));
    return _reply(opcode, args);
  });
}

void main() {
  late _Client client;
  setUp(() => client = _Client());
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(client),
          accountBlocklistProvider.overrideWithValue(client.api),
          contactsListProvider.overrideWith(_Contacts.new),
        ],
        child: const MaterialApp(home: BlockedContactsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  test(
    'Filtered list requires unique valid contacts and ignores accountStatus',
    () async {
      final result = await client.api.listBlockedContacts(client.callSession);
      expect(result.single.name, 'Имя 2');
      for (final bad in [
        [_row(1)],
        [_row(2), _row(2)],
        [
          {..._row(2), 'status': 'HIDDEN', 'accountStatus': 'BLOCKED'},
        ],
        [
          {'id': 2},
        ],
        List.generate(101, (i) => _row(i + 3)),
      ]) {
        client.page = bad;
        await expectLater(
          client.api.listBlockedContacts(client.callSession),
          throwsA(isA<MaxError>()),
        );
      }
    },
  );
  test('Block and unblock require a fresh status and matching list', () async {
    final active = client.callSession;
    await client.api.setContactBlocked(active, 3, blocked: true);
    await client.api.setContactBlocked(active, 3, blocked: true);
    await client.api.setContactBlocked(active, 3, blocked: false);
    expect(client.writes, [
      {'contactId': 3, 'action': 'BLOCK'},
      {'contactId': 3, 'action': 'UNBLOCK'},
    ]);
    expect(client.requests, [32, 34, 32, 36, 32, 36, 32, 34, 32, 36]);
    expect(client.blocked, {2});
  });
  test(
    'Never replay a timeout or accept stale, mismatched or conflicting confirmation',
    () async {
      for (final failure in ['stale', 'drop', 'mismatch', 'conflict']) {
        final testClient =
            _Client()
              ..stale = failure == 'stale'
              ..drop = failure == 'drop'
              ..mismatch = failure == 'mismatch'
              ..page = failure == 'conflict' ? [_row(2)] : null;
        await expectLater(
          testClient.api.setContactBlocked(
            testClient.callSession,
            2,
            blocked: false,
          ),
          throwsA(isA<MaxError>()),
        );
        expect(testClient.writes, hasLength(1));
      }
    },
  );
  test(
    'Session, self and concurrent write guards run before mutating',
    () async {
      final active = client.callSession;
      await expectLater(
        client.api.setContactBlocked(active, 1, blocked: true),
        throwsA(isA<MaxError>()),
      );
      client.barrier = Completer<void>();
      final first = client.api.setContactBlocked(active, 2, blocked: false);
      await expectLater(
        client.api.setContactBlocked(active, 3, blocked: true),
        throwsA(isA<MaxError>()),
      );
      client.newLogin = true;
      client.barrier!.complete();
      await expectLater(first, throwsA(isA<MaxNotConnected>()));
      expect(client.writes, isEmpty);
    },
  );
  testWidgets('Do not present unreadable data as an empty list', (
    tester,
  ) async {
    client.invalid = true;
    await open(tester);
    expect(find.text('Не удалось загрузить чёрный список.'), findsOneWidget);
    client.invalid = false;
    client.blocked.clear();
    await tester.tap(find.text('Обновить список'));
    await tester.pumpAndSettle();
    expect(find.text('В чёрном списке пока никого нет'), findsOneWidget);
    expect(client.writes, isEmpty);
  });
  testWidgets(
    'Cancellation does nothing. Only confirmed removal updates the list',
    (tester) async {
      await open(tester);
      expect(client.requests, [36]);
      await tester.tap(find.byTooltip('Разблокировать'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(client.writes, isEmpty);
      await tester.tap(find.byTooltip('Разблокировать'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Разблокировать'));
      await tester.pumpAndSettle();
      expect(client.writes.single, {'contactId': 2, 'action': 'UNBLOCK'});
      expect(find.text('Имя 2'), findsNothing);
    },
  );
  testWidgets(
    'Picker excludes self and blocked contacts. No block before approval',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('Добавить в чёрный список'));
      await tester.pumpAndSettle();
      expect(find.text('Я'), findsNothing);
      expect(find.text('Уже в списке'), findsNothing);
      await tester.tap(find.text('Имя 3'));
      await tester.pumpAndSettle();
      expect(client.writes, isEmpty);
      await tester.tap(find.text('Заблокировать'));
      await tester.pumpAndSettle();
      expect(client.writes.single, {'contactId': 3, 'action': 'BLOCK'});
      expect(find.text('Имя 3'), findsOneWidget);
    },
  );
}
