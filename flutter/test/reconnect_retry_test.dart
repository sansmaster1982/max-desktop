import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _delay = Duration(milliseconds: 50);
const _timeout = MaxTimeout('lost acknowledgement');

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? get lastSyncedChats => null;
  final changes = StreamController<MaxConnectionState>.broadcast(sync: true);
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  @override
  Stream<MaxConnectionState> get connectionState => changes.stream;
  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();

  void change(MaxConnectionState next) {
    currentState = next;
    changes.add(next);
  }

  final requests = <({int? cid, int? chat, int? reply, String text})>[];
  final failures = <MaxError>[_timeout];
  void Function()? onRetry;

  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    requests.add((cid: cid, chat: chatId, reply: replyToId, text: text));
    if (requests.length == 2) onRetry?.call();
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return {
      'message': {'id': 555},
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late AppDatabase db;
  late _Client client;
  late MessagesRepository repo;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
    client = _Client();
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
      retryDelay: _delay,
    );
    await repo.start();
    client.currentState = MaxConnectionState.connected;
  });
  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await client.changes.close();
    await client.pushes.close();
    await db.close();
  });

  Future<String> timeOutSend() async {
    final pending = await repo.sendText(15, 'text', replyToId: 44);
    expect(pending.status, MessageStatus.pending);
    final first = client.requests.single;
    expect(first.cid, isNotNull);
    expect(first.chat, 51);
    expect(first.reply, 44);
    expect(first.text, 'text');
    return pending.localId!;
  }

  // Do not call drainOutbox here. Only the timer or a connection event may
  // trigger delivery. Observe the update emitted after the database write.
  Future<void> waitForAttempt(int count) async {
    await repo.changedChats
        .firstWhere((id) => id == 15 && client.requests.length >= count)
        .timeout(const Duration(seconds: 6));
  }

  Future<void> expectSent(String localId, int attempts) async {
    expect(client.requests, List.filled(attempts, client.requests.first));
    expect(await db.dequeueOutbox(), isEmpty);
    final message = (await db.messages(15)).single;
    expect(message.localId, localId);
    expect(message.id, 555);
    expect(message.status, MessageStatus.sent);
  }

  test('A live connection retries a timed-out reply with its cid', () async {
    final localId = await timeOutSend();
    await waitForAttempt(2);
    await expectSent(localId, 2);
    await Future<void>.delayed(_delay * 2);
    await expectSent(localId, 2);
  });

  test('A timeout during the retry also recovers on the same socket', () async {
    client.failures.add(_timeout);
    final localId = await timeOutSend();
    await waitForAttempt(3);
    await expectSent(localId, 3);
  });

  test('A full reconnect drains immediately and only once', () async {
    final localId = await timeOutSend();
    client.change(MaxConnectionState.reconnecting);
    await Future<void>.delayed(_delay * 2);
    expect(client.requests, hasLength(1));
    final sent = waitForAttempt(2);
    client.change(MaxConnectionState.connected);
    await sent;
    await expectSent(localId, 2);
    await Future<void>.delayed(_delay * 2);
    await expectSent(localId, 2);
  });

  test(
    'A drop during retry waits for a new socket without spending an attempt',
    () async {
      final dropped = Completer<void>();
      client.failures.add(const MaxNotConnected('lost socket'));
      client.onRetry = () {
        client.change(MaxConnectionState.reconnecting);
        dropped.complete();
      };
      final localId = await timeOutSend();
      await dropped.future.timeout(const Duration(seconds: 3));
      // Join the in-flight timer callback while the transport is still offline.
      await repo.drainOutbox();
      expect((await db.dequeueOutbox()).single['attempts'], 0);
      expect(client.requests, hasLength(2));
      final sent = waitForAttempt(3);
      client.change(MaxConnectionState.connected);
      await sent;
      await expectSent(localId, 3);
    },
  );

  test('A late echo prevents another send when the timer fires', () async {
    final localId = await timeOutSend();
    final confirmed = waitForAttempt(1);
    client.pushes.add(
      IncomingMessage(
        chatId: 51,
        sender: 7,
        messageId: 555,
        text: 'text',
        cid: client.requests.single.cid,
        raw: Uint8List(0),
      ),
    );
    await confirmed;
    await Future<void>.delayed(_delay * 2);
    await expectSent(localId, 1);
  });

  test('Stopping cancels retries without dropping queued text', () async {
    final localId = await timeOutSend();
    await repo.stop();
    await Future<void>.delayed(_delay * 2);
    expect(client.requests, hasLength(1));
    expect((await db.dequeueOutbox()).single['local_id'], localId);
    expect((await db.messages(15)).single.status, MessageStatus.pending);
  });

  test('Five timed-out retries stop and leave one failed bubble', () async {
    client.failures.addAll(List.filled(5, _timeout));
    final localId = await timeOutSend();
    await waitForAttempt(6);
    expect(client.requests, List.filled(6, client.requests.first));
    expect(await db.dequeueOutbox(), isEmpty);
    final failed = (await db.messages(15)).single;
    expect(failed.localId, localId);
    expect(failed.status, MessageStatus.failed);
  });

  for (final entry
      in {
        'chat.not.found': MessageStatus.rejected,
        'throttle': MessageStatus.failed,
      }.entries) {
    test('A retry rejected with ${entry.key} stops automatic sends', () async {
      client.failures.add(MaxRejected('rejected', 3, reason: entry.key));
      final localId = await timeOutSend();
      await waitForAttempt(2);
      client.change(MaxConnectionState.reconnecting);
      client.change(MaxConnectionState.connected);
      await Future<void>.delayed(_delay * 2);
      expect(client.requests, List.filled(2, client.requests.first));
      expect(await db.dequeueOutbox(), isEmpty);
      final failed = (await db.messages(15)).single;
      expect(failed.localId, localId);
      expect(failed.status, entry.value);
    });
  }
}
