import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _url = 'https://cdn.max.ru/portrait';

class _Client extends Fake implements MaxClient {
  @override
  final Object callSession = Object();

  Map<String, Object?> record = {};

  @override
  String get token => 'mock';

  @override
  Future<Map<String, dynamic>> findContactByPhone(String phone) async => {
    'id': 17,
    'phone': phone,
    'name': 'Имя',
    'avatarUrl': _url,
  };

  @override
  Future<Map<String, dynamic>> contactInfo(List<int> ids) async => {
    'contacts': [
      {
        'contact': {'id': 17, ...record},
      },
      {'id': 42, 'name': 'Не запрошен'},
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test(
    'partial contact updates retain name and avatar, explicit removal clears both portrait sources',
    () async {
      final db = await AppDatabase.openAt(inMemoryDatabasePath);
      addTearDown(db.close);
      final client = _Client();
      final repo = ContactsRepository(client: client, db: db);
      final chats = ChatsRepository(client: client, db: db);
      final lookup = await repo.bulkLookupByPhones(['+70000000001']);
      expect(lookup.found, 1);
      expect((await db.contact(17))?.avatarUrl, _url);
      await db.upsertChat(
        const MaxChat(
          id: 42,
          peerUserId: 17,
          nameLocked: true,
          title: 'Моё имя',
        ),
      );
      await db.upsertChat(const MaxChat(id: 17, isGroup: true));
      for (final fields in [
        <String, Object?>{},
        {'baseUrl': 'https://untrusted.example/portrait'},
      ]) {
        client.record = fields;
        await repo.refresh([17]);
        expect(
          await db.contact(17),
          const MaxContact(
            id: 17,
            name: 'Имя',
            phone: '+70000000001',
            avatarUrl: _url,
          ),
        );
      }
      expect(await db.contact(42), isNull);
      client.record = {'baseUrl': 'https://cdn.max.ru/updated'};
      await repo.refresh([17]);
      final list = await chats.listLocal();
      final dialog = list.singleWhere((row) => row.id == 42);
      expect(dialog.title, 'Моё имя');
      expect(dialog.avatarUrl, client.record['baseUrl']);
      expect(await chats.get(42), dialog);
      expect(list.singleWhere((row) => row.id == 17).avatarUrl, isNull);
      await db.upsertChat(dialog);
      client.record = {'baseUrl': null};
      await repo.refresh([17]);
      expect((await db.contact(17))?.avatarUrl, isNull);
      expect((await chats.get(42))?.avatarUrl, isNull);
      expect((await db.contact(17))?.name, 'Имя');
    },
  );
}
