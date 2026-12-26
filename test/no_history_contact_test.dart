import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _owner = 7, _peer = 215, _server = 64;
const _name = 'Дина Тестова';

/// Exercise the real frame encoder, login, directory and send code without
/// creating any sockets or referring to a device, account or phone book.
class _Wire implements MaxTransport {
  final _input = StreamController<Uint8List>();
  final sent = <Map>[];
  final ops = <int>[];
  bool strings = false;
  Map<String, Object?> overrideAck = {};
  @override
  Stream<Uint8List> get input => _input.stream;
  @override
  Future<void> flush() async {}
  @override
  void destroy() => unawaited(_input.close());

  @override
  void add(Uint8List data) {
    final head = ByteData.sublistView(data);
    final op = head.getUint16(4);
    if (data[1] != 0 || op == 1) return;
    ops.add(op);
    final reply = <String, Object?>{};
    switch (op) {
      case MaxOp.login:
        reply['profile'] = {
          'contact': {'id': _owner},
        };
        reply['chats'] = [];
        reply['contacts'] = [];
      case 60:
        reply['total'] = 1;
        reply['result'] = [
          {
            'contact': {
              'summary': '',
              'contact': {
                'id': _peer,
                'updateTime': 1,
                'names': [
                  {'type': 'ONEME', 'name': _name},
                ],
              },
            },
          },
        ];
      case MaxOp.sendMessage:
        final request =
            MaxCodec.tryUnpack(Uint8List.sublistView(data, 10)) as Map;
        sent.add(request);
        final cid = request['message']['cid'] as int;
        final id = 1000 + sent.length;
        reply['chatId'] = strings ? _server.toString() : _server;
        reply['message'] = {
          'sender': _owner,
          'cid': strings ? cid.toString() : cid,
          'id': strings ? id.toString() : id,
          ...overrideAck,
        };
    }
    _input.add(
      MaxCodec.frame(seq: head.getUint16(2), opcode: op, payload: reply)
        ..[1] = 1,
    );
  }
}

class _LocalClient extends MaxClient {
  _LocalClient() : super(logger: Logger(level: Level.off));
  final wire = _Wire();
  @override
  Future<MaxTransport> openSocket() async => wire;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late _LocalClient client;
  late AppDatabase db;
  late MessagesRepository messages;
  late ChatsRepository chats;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(_owner);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    client = _LocalClient();
    await client.connect(deviceType: 'WEB');
    await client.login('fixture');
    messages = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
    await messages.start();
    chats = ChatsRepository(client: client, db: db);
  });
  tearDown(() async {
    await messages.stop();
    messages.uploader.close();
    await client.close();
    await db.close();
  });

  Future<int> open() async {
    final contacts = ContactsRepository(client: client, db: db);
    final person = (await contacts.searchPeople(_name)).single;
    expect(person.savedInMax, isFalse);
    expect(await db.contact(person.id), isNull);
    final local = await chats.localIdForPeer(
      person.id,
      displayName: person.name,
    );
    await chats.ensureExists(local, peerUserId: person.id);
    expect((await db.chat(local))!.title, _name);
    return local;
  }

  for (final collision in [false, true]) {
    test(
      collision
          ? 'a different chat already owns the peer number'
          : 'first message from search needs no saved contact or dialog history',
      () async {
        if (collision) {
          await db.upsertChat(
            const MaxChat(
              id: _peer,
              isGroup: true,
              serverChatId: _peer,
              title: 'Group',
            ),
          );
          client.wire.strings = true;
        }
        final id = await open();
        if (collision) expect(id, isNot(_peer));
        expect((await db.chat(id))!.serverChatId, isNull);
        expect(await messages.syncHistory(id), isEmpty);
        expect(client.wire.ops, isNot(contains(MaxOp.chatHistory)));
        expect(client.wire.sent, isEmpty);

        final first = await messages.sendText(id, 'Привет');
        final request = client.wire.sent.single;
        expect(request['userId'], _peer);
        expect(request.containsKey('chatId'), isFalse);
        expect(first.status, MessageStatus.sent);
        expect(first.id, 1001);
        expect((await db.chat(id))!.serverChatId, _server);
        expect((await db.chatByServerId(_server))!.id, id);
        expect(await open(), id);
        expect((await db.dialogsForPeer(_peer)).single.id, id);
        expect((await messages.localHistory(id)).single.text, 'Привет');
        expect((await messages.sendText(id, 'Ещё')).id, 1002);
        expect(client.wire.sent.last['chatId'], _server);
        expect(client.wire.sent.last.containsKey('userId'), isFalse);
        expect(client.wire.sent, hasLength(2));
        expect(await db.chats(), hasLength(collision ? 2 : 1));
        if (collision) {
          expect((await db.chat(_peer))!.isGroup, isTrue);
          expect(await db.messages(_peer), isEmpty);
        }
      },
    );
  }

  test('a conflicting echo cannot bind a previously unknown dialog', () async {
    client.wire.overrideAck = {'cid': -1};
    final id = await open();
    await messages.sendText(id, 'Привет');
    expect((await db.chat(id))!.serverChatId, isNull);
    expect(await db.chatByServerId(_server), isNull);
  });
}
