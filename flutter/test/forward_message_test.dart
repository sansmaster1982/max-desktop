import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/dark_outbox_policy.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/forward_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int myProfileId = 7;
  final sent = <ForwardMessageRequest>[];
  Map<String, dynamic> answer = {
    'chatId': 82,
    'message': {'id': 502, 'time': 200},
  };
  void Function()? onSend;
  final history = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> forwardMessage(
    ForwardMessageRequest request,
  ) async {
    sent.add(request);
    onSend?.call();
    return answer;
  }

  @override
  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async => history;
}

const _source = MaxMessage(
  id: 501,
  chatId: 15,
  senderId: 17,
  text: 'local only',
  timeMs: 100,
  direction: MessageDirection.incoming,
);

Map<String, dynamic> _echo(Map<String, dynamic> body) => {
  'id': 502,
  'sender': 7,
  'time': 200,
  'text': '',
  'link': {
    'type': 'FORWARD',
    'chatId': 51,
    'message': {'type': 'USER', 'id': 501, 'sender': 17, 'time': 100, ...body},
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late _Client client;
  late AppDatabase db;
  late MessagesRepository repo;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(
      const MaxChat(id: 15, serverChatId: 51, peerUserId: 17),
    );
    await db.upsertChat(
      const MaxChat(id: 32, serverChatId: 82, peerUserId: 45),
    );
    await db.insertMessage(_source);
    client = _Client();
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
  });
  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await db.close();
  });

  Future<void> forward({int target = 32, bool Function()? current}) =>
      repo.forwardMessage(
        sourceChatId: 15,
        messageId: 501,
        targetChatId: target,
        current: current ?? () => true,
      );

  test(
    'direct forward sends a reference only and enriches a partial ACK',
    () async {
      await forward();
      final sent = client.sent.single;
      expect(sent.toPayload(), {
        'userId': 45,
        'message': {
          'cid': sent.cid,
          'text': '',
          'link': {'type': 'FORWARD', 'chatId': 51, 'messageId': 501},
        },
        'notify': true,
      });
      expect((await db.messages(32)).single.text, forwardLabel);
      client.history.add(_echo({'text': 'from MAX'}));
      await repo.syncHistory(32);
      final message = (await db.messages(32)).single;
      expect(message.id, 502);
      expect(message.senderId, 7);
      expect(message.text, '$forwardLabel\nfrom MAX');
      expect((await db.chat(32))!.lastMessagePreview, message.text);
    },
  );

  test('group and audio use chatId without uploading any file', () async {
    await db.upsertChat(
      const MaxChat(id: 12, isGroup: true, serverChatId: -93),
    );
    client.answer['chatId'] = -93;
    await db.insertAttach(
      const MaxAttach(
        type: MaxAttachType.audio,
        localPath: 'not-for-transport',
      ),
      chatId: 15,
      messageServerId: 501,
    );
    client.answer['message'] = _echo({
      'attaches': [
        {'_type': 'AUDIO', 'url': 'do-not-import'},
      ],
    });
    await forward(target: 12);
    final payload = client.sent.single.toPayload();
    expect(payload['chatId'], -93);
    expect(payload.containsKey('userId'), isFalse);
    expect((payload['message'] as Map).containsKey('attaches'), isFalse);
    final message = (await db.messages(12)).single;
    expect(message.text, '$forwardLabel\nГолосовое сообщение');
    expect(message.attaches, isEmpty);
  });

  test(
    'unconfirmed, conflicting or repeated source ID never claims success',
    () async {
      for (final answer in <Map<String, dynamic>>[
        {
          'message': {'id': 502},
        },
        {'chatId': 82, 'message': {}},
        {
          'chatId': 99,
          'message': {'id': 502},
        },
        {
          'chatId': 82,
          'message': {'id': 501},
        },
        {
          'chatId': 82,
          'message': {'id': 502, 'cid': 3},
        },
        {
          'chatId': 82,
          'message': {'id': 502, 'sender': 17},
        },
        {
          'chatId': 82,
          'message': _echo({'id': 999}),
        },
      ]) {
        client.answer = answer;
        await expectLater(forward(), throwsA(isA<MaxError>()));
      }
      expect(client.sent, hasLength(7));
      expect(await db.messages(32), isEmpty);
      expect(await db.raw.query('outbox'), isEmpty);
    },
  );

  test(
    'source and target policies stay locked until the single RPC ends',
    () async {
      final bindings = [
        DarkOutboxPolicy.binding(7, 15, false, 17),
        DarkOutboxPolicy.binding(7, 32, false, 45),
      ];
      client.onSend = () {
        for (final key in bindings) {
          expect(DarkOutboxPolicy.acquire(key), isFalse);
        }
        throw const MaxTimeout('synthetic');
      };
      await expectLater(forward(), throwsA(isA<MaxTimeout>()));
      expect(client.sent, hasLength(1));
      expect(await db.raw.query('outbox'), isEmpty);
      for (final key in bindings) {
        expect(DarkOutboxPolicy.acquire(key), isTrue);
        DarkOutboxPolicy.release(key);
      }
    },
  );

  test(
    'blocked source or target and a stale view cannot start a write',
    () async {
      for (final key in [
        DarkOutboxPolicy.binding(7, 15, false, 17),
        DarkOutboxPolicy.binding(7, 32, false, 45),
      ]) {
        await const FlutterSecureStorage().write(key: key, value: 'test');
        await expectLater(forward(), throwsA(isA<MaxError>()));
        await const FlutterSecureStorage().delete(key: key);
      }
      var check = 0;
      await expectLater(
        forward(current: () => ++check == 1),
        throwsA(isA<MaxError>()),
      );
      expect(check, 2);
      expect(client.sent, isEmpty);
    },
  );

  test(
    'protected packets, bound rows and encrypted files stay local',
    () async {
      final packet = 'AQE${'A' * 80}';
      await db.raw.update('messages', {'text': packet});
      await expectLater(forward(), throwsA(isA<MaxError>()));
      await db.raw.update('messages', {'text': 'x', 'dm_binding': 'bound'});
      await expectLater(forward(), throwsA(isA<MaxError>()));
      await db.raw.update('messages', {'dm_binding': null});
      await db.insertAttach(
        const MaxAttach(type: MaxAttachType.file, fileName: 'dm.DARKM'),
        chatId: 15,
        messageServerId: 501,
      );
      await expectLater(forward(), throwsA(isA<MaxError>()));
      expect(client.sent, isEmpty);
      expect(forwardCaption(_echo({'text': packet})), protectedForwardLabel);
      expect(
        forwardCaption(_echo({'link': {}, 'text': 'nested'})),
        forwardLabel,
      );
    },
  );

  test(
    'wrong account, pending source and account switch cannot commit',
    () async {
      client.myProfileId = 8;
      await expectLater(forward(), throwsA(isA<MaxError>()));
      client.myProfileId = 7;
      await db.raw.update('messages', {'status': 'pending'});
      await expectLater(forward(), throwsA(isA<MaxError>()));
      await db.raw.update('messages', {'status': 'sent'});
      expect(client.sent, isEmpty);
      client.onSend = () => client.myProfileId = 8;
      await expectLater(forward(), throwsA(isA<MaxError>()));
      expect(client.sent, hasLength(1));
      expect(await db.messages(32), isEmpty);
    },
  );
}
