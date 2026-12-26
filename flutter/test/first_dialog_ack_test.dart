import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  final sent = Completer<int>();
  final ack = Completer<Map<String, dynamic>>();
  @override
  int get myProfileId => 7;
  @override
  MaxConnectionState get currentState => MaxConnectionState.disconnected;
  @override
  List<dynamic>? get lastSyncedChats => null;
  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();
  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    sent.complete(cid!);
    return ack.future;
  }
}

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
      const MaxChat(id: 15, peerUserId: 15, title: 'Local', nameLocked: true),
    );
    client = _Client();
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
    await repo.start();
  });
  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await client.pushes.close();
    await db.close();
  });

  Future<void> echo(int cid) async {
    final done = repo.changedChats.firstWhere((id) => id == 51);
    client.pushes.add(
      IncomingMessage(
        chatId: 51,
        sender: 7,
        messageId: 701,
        text: 'hello',
        cid: cid,
        raw: Uint8List(0),
      ),
    );
    await done.timeout(const Duration(seconds: 3));
  }

  test(
    'First send: push before ACK retains local identity and reply',
    () async {
      final sending = repo.sendText(15, 'hello', replyToId: 31);
      final cid = await client.sent.future;
      await echo(cid);
      expect(await db.chats(), hasLength(2));
      client.ack.complete({
        'chatId': 51,
        'message': {'id': 701, 'cid': cid},
      });
      expect((await sending).status, MessageStatus.sent);
      final chat = (await db.chats()).single;
      expect(chat.id, 15);
      expect(chat.title, 'Local');
      expect(chat.peerUserId, 15);
      expect(chat.serverChatId, 51);
      final message = (await db.messages(15)).single;
      expect(message.id, 701);
      expect(message.replyToId, 31);
      expect(message.localId, isNotNull);
      expect(await db.messages(51), isEmpty);
    },
  );

  test('A known peer owning the route is never reassigned', () async {
    await db.upsertChat(
      const MaxChat(id: 51, peerUserId: 38, serverChatId: 51, title: 'Чат 51'),
    );
    final sending = repo.sendText(15, 'hello');
    final cid = await client.sent.future;
    await echo(cid);
    client.ack.complete({
      'chatId': 51,
      'message': {'id': 701, 'cid': cid},
    });
    await sending;
    expect((await db.chat(15))!.serverChatId, isNull);
    expect((await db.chatByServerId(51))!.peerUserId, 38);
    expect((await db.messages(51)).single.id, 701);
    expect((await db.messages(15)).single.id, isNull);
  });
}
