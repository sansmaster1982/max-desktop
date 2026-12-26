import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/data/local/dark_outbox_policy.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.disconnected;
  @override
  List<dynamic>? get lastSyncedChats => null;
  final pushes = StreamController<IncomingMessage>.broadcast(sync: true);
  @override
  Stream<IncomingMessage> get incomingStream => pushes.stream;
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();
}

class _Storage extends SecureStorage {
  void Function(String)? duringCheck;
  @override
  Future<bool> darkRequired(String binding) async {
    final required = await super.darkRequired(binding);
    duringCheck?.call(binding);
    return required;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test(
    'Desktop previews fail closed on protected chats, policy changes and codes',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final storage = _Storage();
      await storage.writeMyUserId(7);
      final db = await AppDatabase.openAt(inMemoryDatabasePath);
      await db.upsertChat(
        const MaxChat(id: 15, serverChatId: 51, isGroup: true),
      );
      final client = _Client();
      final alerts = <String?>[];
      var ready = Completer<void>();
      var show = true;
      final repo = MessagesRepository(
        client: client,
        db: db,
        storage: storage,
        logger: Logger(level: Level.off),
        wantsDesktopPreview: (owner) => owner == 7 && show,
        onDesktopMessage: (owner, preview) async {
          alerts.add(preview);
          ready.complete();
        },
      );
      addTearDown(() async {
        await repo.stop();
        repo.uploader.close();
        await client.pushes.close();
        await db.close();
      });
      await repo.start();
      client.currentState = MaxConnectionState.connected;
      var serverId = 400;
      Future<String?> receive(String text) async {
        ready = Completer<void>();
        client.pushes.add(
          IncomingMessage(
            chatId: 51,
            sender: 8,
            messageId: ++serverId,
            text: text,
            raw: Uint8List(0),
          ),
        );
        await ready.future.timeout(const Duration(seconds: 3));
        return alerts.last;
      }

      expect(await receive('  First\nline  '), 'First line');
      expect(await receive('Code 123456'), isNull);
      show = false;
      expect(await receive('No preview'), isNull);
      final queued = receive('Received before opt-in');
      show = true;
      expect(await queued, isNull);
      final key = DarkOutboxPolicy.binding(7, 15, true, null);
      expect(DarkOutboxPolicy.acquire(key), isTrue);
      final protected = receive('Received during policy change');
      DarkOutboxPolicy.release(key);
      expect(await protected, isNull);
      storage.duringCheck = (binding) {
        if (DarkOutboxPolicy.acquire(binding)) {
          DarkOutboxPolicy.release(binding);
        }
      };
      expect(await receive('Protection changed'), isNull);
      storage.duringCheck = null;
      expect(await receive('Ordinary message'), 'Ordinary message');
      await const FlutterSecureStorage().write(key: key, value: 'test-only');
      expect(await receive('Plaintext in protected chat'), isNull);
      await const FlutterSecureStorage().delete(key: key);
      await const FlutterSecureStorage().write(
        key: 'maxim_dm_password_$key',
        value: 'test-only',
      );
      expect(await receive('Missing verifier'), isNull);
    },
  );
}
