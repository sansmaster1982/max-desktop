import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';
import 'package:maxim_messenger/state/contacts_controller.dart';
import 'package:maxim_messenger/state/providers.dart';

class _Socket implements MaxTransport {
  int owner = 99;
  Object? contacts;
  final _input = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get input => _input.stream;
  @override
  void destroy() => unawaited(_input.close());
  @override
  Future<void> flush() async {}

  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final op = header.getUint16(4);
    final payload = <String, Object?>{
      if (op == MaxOp.login) ...{
        'profile': {
          'contact': {'id': owner},
        },
        if (contacts != null) 'contacts': contacts,
      },
    };
    _input.add(
      MaxCodec.frame(seq: header.getUint16(2), opcode: op, payload: payload)
        ..[1] = 1,
    );
  }
}

class _Client extends MaxClient {
  _Client() : super(deviceIdLoader: () async => 'test-device');
  late _Socket socket;
  @override
  Future<MaxTransport> openSocket() async => socket = _Socket();
}

class _Local extends Fake implements AppDatabase {
  final rows = <MaxContact>[];
  Completer<List<MaxContact>>? pending;
  @override
  Future<List<MaxContact>> contacts() async => pending?.future ?? [...rows];
  @override
  Future<void> deleteContact(int id) async =>
      rows.removeWhere((c) => c.id == id);
}

const _person = {
  'id': 42,
  'flags': 512,
  'names': [
    {'type': 'ONEME', 'firstName': 'Алёна', 'lastName': 'Петрова'},
    {'type': 'CUSTOM', 'name': 'Сестра'},
  ],
};

void main() {
  late _Client client;
  late _Local db;
  late ProviderContainer scope;
  setUp(() async {
    client = _Client();
    await client.connect(deviceType: 'WEB');
    db = _Local();
    scope = ProviderContainer(
      overrides: [
        contactsRepositoryProvider.overrideWith(
          (ref) async => ContactsRepository(client: client, db: db),
        ),
      ],
    );
  });
  tearDown(() async {
    scope.dispose();
    await client.close();
  });

  Future<void> login(Object? contacts) async {
    client.socket.contacts = contacts;
    await client.login('fixture');
    await Future<void>.delayed(Duration.zero);
  }

  Future<List<MaxContact>> people() => scope.read(contactsListProvider.future);

  test(
    'LOGIN before Contacts supplies names without chats or DB writes',
    () async {
      await login([
        {'contact': _person},
        {'id': '45', 'name': 'Иван', 'phone': 70000000001},
        _person,
      ]);
      final all = await people();
      expect(all.map((c) => c.id), [42, 45]);
      expect(all.first.savedInMax, isTrue);
      expect(all.last.savedInMax, isFalse);
      expect(all.first.name, 'Сестра');
      expect(filterContacts(all, 'ПЕТР алЕна').single.id, 42);
      expect(filterContacts(all, 'сес').single.id, 42);
      expect(filterContacts(all, '8 (000) 000-00-01').single.id, 45);
      expect(db.rows, isEmpty);
      expect(client.lastSyncedChats, isNull);
      expect(
        all.first.toMap().keys,
        unorderedEquals(['id', 'name', 'phone', 'avatar_url']),
      );
    },
  );

  test('A live page supersedes old aliases and respects removals', () async {
    db.rows.add(const MaxContact(id: 42, name: 'Друг', phone: '+70000000002'));
    expect((await people()).single.savedInMax, isFalse);
    await login([_person]);
    final combined = (await people()).single;
    expect(combined.savedInMax, isTrue);
    expect(combined.phone, '+70000000002');
    expect(combined.aliases, containsAll(['Алёна Петрова', 'Друг']));
    await login([
      {'id': 42, 'name': 'Виктория'},
    ]);
    expect(filterContacts(await people(), 'Сестра'), isEmpty);
    expect((await people()).single.savedInMax, isFalse);
    await login([
      {'id': 42, 'status': 'REMOVED'},
      _person,
    ]);
    expect(await people(), isEmpty);
    expect(db.rows.single.name, 'Друг');
    await login([]);
    expect(await people(), isEmpty);
    await login([_person]);
    expect((await people()).single.savedInMax, isTrue);
  });

  test('Only complete numbers from allowed projections are searchable', () {
    MaxContact? profile(Object phone, {bool show = true}) =>
        LoginContacts.readProfile(42, {
          ..._person,
          'phone': phone,
        }, includePhone: show);
    expect(profile(70000000001.0)?.phone, '+70000000001');
    expect(profile(82100000001)?.phone, '+82100000001');
    expect(profile('+70000000001')?.phone, '+70000000001');
    expect(profile(70000000001.5)?.phone, isNull);
    expect(profile('*** *** 1234')?.phone, isNull);
    expect(profile(70000000001, show: false)?.phone, isNull);
    expect(profile({'unexpected': true})?.name, 'Сестра');
  });

  test(
    'Invalid, hidden, own, restricted and service records are not searchable',
    () async {
      await login([
        {..._person, 'id': 99},
        {..._person, 'id': 0},
        {..._person, 'id': '0x43'},
        {..._person, 'id': 1, 'flags': 2},
        {..._person, 'id': 2, 'flags': 8},
        {..._person, 'id': 3, 'flags': '512'},
        {..._person, 'id': 4, 'status': 'DELETED'},
        {..._person, 'id': 5, 'accountStatus': 1},
        {
          'contact': {..._person, 'id': 6},
          'restricted': true,
        },
        {
          'contact': {..._person, 'id': 7},
          'status': 'BLOCKED',
        },
        {..._person, 'id': 8, 'status': 'HIDDEN'},
        {
          'id': 9,
          'phone': 'masked',
          'names': ['invalid'],
        },
        {..._person, 'id': 10, 'flags': 0},
      ]);
      final only = (await people()).single;
      expect(only.id, 10);
      expect(only.name, 'Алёна Петрова');
      expect(only.aliases, isEmpty);
    },
  );

  test(
    'Local removal survives reconnect, verified save restores membership',
    () async {
      await login([_person]);
      expect((await people()).single.id, 42);
      final notifier = scope.read(contactsListProvider.notifier);
      await notifier.removeContact(42);
      await notifier.refresh();
      await login([_person]);
      expect(await people(), isEmpty);
      client.loginContacts.remember(
        const MaxContact(id: 42, name: 'Сестра', savedInMax: true),
      );
      await Future<void>.delayed(Duration.zero);
      expect((await people()).single.savedInMax, isTrue);
    },
  );

  test(
    'A delayed local read cannot leak after logout or into a new account',
    () async {
      await login([_person]);
      expect((await people()).single.id, 42);
      db.pending = Completer();
      final pending = scope.read(contactsListProvider.notifier).refresh();
      await Future<void>.delayed(Duration.zero);
      await client.close();
      db.pending!.complete([const MaxContact(id: 44, name: 'Старый контакт')]);
      await pending;
      await Future<void>.delayed(Duration.zero);
      expect(await people(), isEmpty);
      await client.connect(deviceType: 'WEB');
      client.socket.owner = 100;
      await login([
        {'id': 123, 'name': 'Новый контакт'},
      ]);
      expect(await people(), isEmpty);
      expect(client.loginContacts.merge([]).single.id, 123);
    },
  );
}
