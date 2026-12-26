import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';

const _number = '+70000000001';
Map<String, dynamic> _person({
  int id = 20,
  int flags = 0,
  int clock = 1,
  String? custom,
}) => {
  'id': id,
  'flags': flags,
  'updateTime': clock,
  'names': [
    {'type': 'ONEME', 'firstName': 'Анна'},
    if (custom != null)
      {'type': 'CUSTOM', 'firstName': custom, 'lastName': 'Тестова'},
  ],
};

Map _hit(Map record, {bool restricted = false}) => {
  'highlights': [],
  'contact': {'contact': record, 'summary': '', 'restricted': restricted},
};

class _Client extends Fake implements MaxClient {
  @override
  Object callSession = Object();
  @override
  int myProfileId = 1;
  final calls = <int>[];
  final payloads = <Map>[];
  final replies = <FutureOr<Object?>>[];
  @override
  Future<Map<String, dynamic>> findContactByPhone(String phone) async {
    calls.add(46);
    payloads.add({'phone': phone});
    return await replies.removeAt(0) as Map<String, dynamic>;
  }

  @override
  ContactDirectory get contactDirectory =>
      ContactDirectory(this, (session, opcode, payload) async {
        expect(identical(session, callSession), isTrue);
        calls.add(opcode);
        payloads.add(payload);
        final data = await replies.removeAt(0);
        if (data is Exception) throw data;
        return MaxFrame(
          cmd: data is Map && data.containsKey('error') ? 3 : 1,
          seq: calls.length,
          opcode: opcode,
          body: Uint8List(0),
          decoded: data,
        );
      });
}

class _Db extends Fake implements AppDatabase {
  final saved = <MaxContact>[];
  @override
  Future<MaxContact?> contact(int id) async => null;
  @override
  Future<void> upsertContact(MaxContact c, {bool clearAvatar = false}) async {
    saved.add(c);
  }
}

void main() {
  late _Client client;
  late _Db db;
  late ContactsRepository repo;
  setUp(() {
    client = _Client();
    db = _Db();
    repo = ContactsRepository(client: client, db: db);
  });

  test(
    'explicit search sends one name and projects only available people',
    () async {
      final rows = [
        {
          'chat': {'id': 10},
        },
        {
          'channel': {'id': 12},
        },
        {
          'message': {'id': 15},
        },
        {'unknown': true},
        _hit({..._person(id: 18), 'names': []}),
        _hit(_person(id: 1)),
        _hit(_person(id: 11, flags: 2)),
        _hit(_person(id: 12, flags: 8)),
        _hit(_person(id: 13), restricted: true),
        _hit({..._person(id: 14), 'status': 'BLOCKED'}),
        _hit({..._person(id: 15), 'accountStatus': 2}),
        _hit({..._person(), 'phone': _number}),
        _hit(_person()),
        _hit(_person(id: 21, flags: 512, custom: 'Аня')),
      ];
      client.replies.add({'result': rows, 'total': rows.length});
      final results = await repo.searchPeople('  Анна  ');
      expect(client.calls, [60]);
      expect(client.payloads.single, {
        'query': 'Анна',
        'type': 'ALL',
        'count': 40,
      });
      expect(results.map((e) => e.id), [20, 21]);
      expect(results.first.phone, isNull);
      expect(results.first.savedInMax, isFalse);
      expect(results.last.name, 'Аня Тестова');
      expect(results.last.savedInMax, isTrue);
      expect(db.saved, isEmpty);
      expect(client.loginContacts.merge([]), isEmpty);
    },
  );

  test('a phone or paste cannot be sent as a name query', () async {
    for (final query in [
      '',
      'а',
      '8 000 000 00 01',
      'тел. 8 000 000 00 01 Анна',
      'Анна +7',
      'tel:123',
      'ааа@тест.ру',
      'А\nБ',
      '1234567Анна',
      'а' * 101,
    ]) {
      await expectLater(repo.searchPeople(query), throwsFormatException);
    }
    expect(isPeopleQuery('Иван 42'), isTrue);
    expect(isPeopleQuery("O'Brian"), isTrue);
    expect(client.calls, isEmpty);
  });

  test(
    'a server refusal or an unknown schema is not a successful empty page',
    () async {
      client.replies.addAll([
        {'error': 'denied', 'message': _number},
        {'contacts': []},
        {
          'result': [_person()],
          'total': 1,
        },
        {'result': [], 'total': 0},
      ]);
      for (var i = 0; i < 3; i++) {
        await expectLater(
          repo.searchPeople('Анна'),
          throwsA(
            isA<MaxError>().having(
              (e) => e.message,
              'private details',
              isNot(contains(_number)),
            ),
          ),
        );
      }
      expect(await repo.searchPeople('Анна'), isEmpty);
    },
  );

  test(
    'creation confirms the name, number, and MAX membership before caching',
    () async {
      client.replies.addAll([
        {
          'new': true,
          'contact': {..._person(), 'phone': 70000000001.0},
        },
        {
          'contacts': [_person(flags: 512, custom: 'Аня')],
        },
      ]);
      final saved = await repo.createContact(
        phone: '8 (000) 000-00-01',
        firstName: ' Аня ',
        lastName: ' Тестова ',
      );
      expect(client.calls, [41, 32]);
      expect(client.payloads, [
        {'phone': _number, 'firstName': 'Аня', 'lastName': 'Тестова'},
        {
          'contactIds': [20],
        },
      ]);
      expect(saved.phone, _number);
      expect(saved.name, 'Аня Тестова');
      expect(saved.aliases, ['Анна']);
      expect(saved.savedInMax, isTrue);
      expect(db.saved.single, saved);
      expect(client.loginContacts.merge([]).single, saved);
    },
  );

  test(
    'phone lookup accepts integral wire numbers without calling ADD',
    () async {
      client.replies.add({
        'id': 20,
        'phone': 70000000001.0,
        'name': 'Анна',
        'savedInMax': true,
      });
      final lookup = await repo.findByPhone('8 (000) 000 00 01');
      expect(client.calls, [46]);
      expect(client.payloads.single, {'phone': _number});
      expect(lookup.phone, _number);
      expect(lookup.savedInMax, isTrue);
      expect(matchesContactPhone(81234567890, '+81234567890'), isTrue);
      expect(matchesContactPhone('+81234567890', '+71234567890'), isFalse);
    },
  );

  test('a late phone response never gets stored in a new account', () async {
    final reply = Completer<Map<String, dynamic>>();
    client.replies.add(reply.future);
    final pending = repo.findByPhone(_number);
    client.callSession = Object();
    reply.complete({'id': 20, 'phone': _number, 'name': 'Анна'});
    await expectLater(pending, throwsStateError);
    expect(db.saved, isEmpty);
  });

  test(
    'an existing contact is not renamed and a refusal is not a timeout',
    () async {
      client.replies.addAll([
        {'new': false, 'contact': _person()},
        {
          'contacts': [_person(flags: 512)],
        },
        {'error': 'user.not.found', 'message': _number},
      ]);
      final existing = await repo.createContact(
        phone: _number,
        firstName: 'ABC',
      );
      expect(existing.name, 'Анна');
      await expectLater(
        repo.createContact(phone: _number, firstName: 'ABC'),
        throwsA(
          isA<MaxError>().having((e) => e.message, 'code', 'contact.not.found'),
        ),
      );
      expect(client.calls, [41, 32, 41]);
      expect(db.saved, hasLength(1));
    },
  );

  test('invalid fields never trigger a contact write', () async {
    for (final first in ['', 'А' * 61, 'А\u0000Б']) {
      await expectLater(
        repo.createContact(phone: _number, firstName: first),
        throwsFormatException,
      );
    }
    await expectLater(
      repo.createContact(phone: '8 000', firstName: 'А'),
      throwsFormatException,
    );
    await expectLater(repo.addContact(1), throwsFormatException);
    expect(client.calls, isEmpty);
  });

  test(
    'unknown write outcomes never create a local entry or trigger a replay',
    () async {
      for (final record in [
        _person(flags: 512, custom: 'Иван'),
        _person(flags: 0, custom: 'Аня'),
        _person(id: 21, flags: 512, custom: 'Аня'),
        _person(clock: 0, flags: 512, custom: 'Аня'),
        {..._person(flags: 512, custom: 'Аня'), 'phone': 70000000002},
        {..._person(flags: 512, custom: 'Аня'), 'status': 'REMOVED'},
      ]) {
        client.replies.addAll([
          {'new': true, 'contact': _person()},
          {
            'contacts': [record],
          },
        ]);
        await expectLater(
          repo.createContact(
            phone: _number,
            firstName: 'Аня',
            lastName: 'Тестова',
          ),
          throwsA(isA<ContactWriteUnconfirmed>()),
        );
      }
      client.replies.add(TimeoutException('test'));
      await expectLater(
        repo.createContact(phone: _number, firstName: 'Аня'),
        throwsA(isA<ContactWriteUnconfirmed>()),
      );
      expect(client.calls.where((op) => op == 41), hasLength(7));
      expect(db.saved, isEmpty);
      expect(client.loginContacts.merge([]), isEmpty);
    },
  );

  test(
    'add by ID uses no name or phone and never duplicates an existing contact',
    () async {
      final saved = _person(flags: 512);
      client.replies.addAll([
        {
          'contacts': [_person()],
        },
        <String, Object?>{},
        {
          'contacts': [saved],
        },
        {
          'contacts': [saved],
        },
      ]);
      expect((await repo.addContact(20)).name, 'Анна');
      expect((await repo.addContact(20)).savedInMax, isTrue);
      expect(client.calls, [32, 34, 32, 32]);
      expect(client.payloads[1], {'action': 'ADD', 'contactId': 20});
    },
  );

  test(
    'change of login aborts a pending write, and blocks parallel writes',
    () async {
      final ack = Completer<Object?>();
      client.replies.add(ack.future);
      final pending = repo.createContact(phone: _number, firstName: 'Аня');
      await expectLater(repo.addContact(21), throwsStateError);
      client.callSession = Object();
      ack.complete({'new': true, 'contact': _person()});
      await expectLater(pending, throwsA(isA<ContactWriteUnconfirmed>()));
      expect(client.calls, [41]);
      expect(db.saved, isEmpty);
    },
  );
}
