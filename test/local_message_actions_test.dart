import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/message_pin.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  _Client(this.myProfileId);
  @override
  int myProfileId;
}

class _Messages extends Fake implements MessagesRepository {
  @override
  Stream<int> get changedChats => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late AppDatabase db;
  const chat = MaxChat(id: -42, isGroup: true);
  const first = MaxMessage(
    chatId: -42,
    id: 20,
    timeMs: 100,
    text: 'A local message',
    direction: MessageDirection.incoming,
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.upsertChat(chat);
    await db.insertMessage(first);
  });

  ProviderContainer open(_Client client) {
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((_) async => db),
        maxClientProvider.overrideWithValue(client),
        messagesRepositoryProvider.overrideWith((_) async => _Messages()),
      ],
    );
    addTearDown(scope.dispose);
    return scope;
  }

  test('v13 chats retain their unread count without a manual marker', () async {
    final dir = await Directory.systemTemp.createTemp('maxim-v13-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/chat.db';
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 13,
        onCreate: (database, _) async {
          await database.execute(
            'CREATE TABLE chats (id INTEGER PRIMARY KEY, unread_count INTEGER)',
          );
          await database.insert('chats', {'id': -42, 'unread_count': 7});
        },
      ),
    );
    await old.close();
    final upgraded = await AppDatabase.openAt(path);
    addTearDown(upgraded.close);
    final row = (await upgraded.raw.query('chats')).single;
    expect(row['unread_count'], 7);
    expect(row, containsPair('local_unread_from', null));
  });

  test('Unread follows cached order and survives refresh until read', () async {
    // Tied timestamps and unordered server IDs must follow the visible order.
    await db.insertMessage(first.copyWith(id: 5));
    await db.insertMessage(first.copyWith(id: 1, timeMs: 101));
    await db.insertMessage(
      const MaxMessage(
        chatId: -42,
        id: 3,
        timeMs: 102,
        text: 'Reply',
        direction: MessageDirection.outgoing,
      ),
    );
    final scope = open(_Client(7));
    await scope.read(chatsListProvider.future);
    final controller = scope.read(chatsListProvider.notifier);
    int unread() =>
        scope.read(chatsListProvider).requireValue.single.unreadCount;
    expect(await controller.markUnread(-42, 5), isTrue);
    expect(unread(), 2);
    await db.upsertChat(chat.copyWith(title: 'Updated'));
    await controller.refresh();
    expect(unread(), 2);
    expect((await db.chat(-42))!.title, 'Updated');
    expect(await controller.markUnread(-42, 1), isTrue);
    expect(unread(), 2);
    await controller.markRead(-42);
    expect(unread(), 0);
    expect(await controller.markUnread(-42, 3), isTrue);
    expect(unread(), 1);
    await db.upsertChat(chat.copyWith(unreadCount: 15));
    expect(await controller.markUnread(-42, 5), isTrue);
    expect(unread(), 15);
  });

  test(
    'Missing, hidden and unrelated messages cannot create reminders',
    () async {
      await db.upsertChat(const MaxChat(id: 2));
      expect(await db.markUnread(2, 20), isFalse);
      expect(await db.markUnread(-42, 99), isFalse);
      await db.upsertChat(chat.copyWith(isHidden: true));
      expect(await db.markUnread(-42, 20), isFalse);
      expect((await db.chat(-42))!.unreadCount, 0);
      expect((await db.chat(2))!.unreadCount, 0);
    },
  );

  test(
    'A pin stores only a confirmed ordinary ID per profile and chat',
    () async {
      final client = _Client(7);
      final scope = open(client);
      final pin = messagePinProvider(-42);
      final notifier = scope.read(pin.notifier);
      expect(await notifier.set(20), isTrue);
      expect(scope.read(pin).requireValue, 20);
      expect((await const FlutterSecureStorage().readAll()).values, ['20']);
      expect(await open(_Client(8)).read(pin.future), isNull);
      expect(await scope.read(messagePinProvider(2).future), isNull);
      await db.insertMessage(first.copyWith(id: 21), darkBinding: 'protected');
      await db.insertMessage(
        const MaxMessage(
          chatId: -42,
          id: 22,
          localId: 'local',
          timeMs: 102,
          text: '',
          direction: MessageDirection.outgoing,
        ),
      );
      await db.insertAttach(
        const MaxAttach(type: MaxAttachType.file, fileName: 'file.DARKM'),
        messageLocalId: 'local',
        chatId: -42,
      );
      await db.insertMessage(
        first.copyWith(id: 23, status: MessageStatus.pending),
      );
      for (final id in [21, 22, 23, 99]) {
        expect(await notifier.set(id), isFalse);
      }
      client.myProfileId = 8;
      expect(await notifier.set(null), isFalse);
      final again = open(_Client(7));
      expect(await again.read(pin.future), 20);
      expect(await again.read(pin.notifier).set(null), isTrue);
      expect(await open(_Client(7)).read(pin.future), isNull);
    },
  );
}
