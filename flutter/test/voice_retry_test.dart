import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/data/repositories/upload_repository.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int myProfileId = 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.connected;
  final requests = <({int? cid, List<Map<String, Object?>>? attaches})>[];
  bool refuse = false;
  Map<String, dynamic>? ack;
  final echoed = <Map<String, dynamic>>[];
  final history = <Map<String, dynamic>>[];

  @override
  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async => history;

  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    requests.add((cid: cid, attaches: attaches));
    if (refuse) throw const MaxRejected('busy', 64);
    return ack ??
        {
          'message': {'id': 501, 'attaches': echoed},
        };
  }
}

class _Upload extends Fake implements UploadRepository {
  _Upload(this.database);
  final AppDatabase database;
  final uploads = <List<int>>[];
  bool fail = true;
  Completer<void>? hold;
  final retryStarted = Completer<void>();

  @override
  Future<MaxAttach> upload(
    UploadInput input,
    int attachRowId, {
    void Function(double)? onProgress,
  }) async {
    uploads.add(await File(input.path).readAsBytes());
    if (uploads.length == 2) retryStarted.complete();
    await hold?.future;
    if (fail) throw const UploadError('test failure');
    final a = MaxAttach(
      rowId: attachRowId,
      status: MaxAttachStatus.uploaded,
      type: input.type,
      durationMs: input.durationMs,
      token: 'fixture',
      fileId: 11,
    );
    await database.updateAttach(
      attachRowId,
      status: a.status,
      token: a.token,
      fileId: a.fileId,
    );
    return a;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory cache;
  late AppDatabase db;
  late _Client client;
  late _Upload upload;
  late SecureStorage storage;
  late MessagesRepository repo;
  late DarkChat dark;
  const binding = 'maxim_dm_v1_7_chat_15';
  const samples = [10, 20, 30, 40];
  MessagesRepository repository() => MessagesRepository(
    client: client,
    db: db,
    storage: storage,
    uploader: upload,
    voiceCache: () async => cache,
    logger: Logger(level: Level.off),
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    cache = await Directory.systemTemp.createTemp('maxim-retry-');
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
    await db.upsertChat(const MaxChat(id: 16, serverChatId: 52, isGroup: true));
    client = _Client();
    upload = _Upload(db);
    storage = SecureStorage();
    await storage.writeMyUserId(7);
    repo = repository();
    dark = DarkChat(
      binding: () async => binding,
      cache: () async => cache,
      holdUnprotected: (key) => repo.holdUnprotected(15, key),
    );
    await dark.ready;
  });

  tearDown(() async {
    dark.dispose();
    await repo.stop();
    await db.close();
    await cache.delete(recursive: true);
  });

  Future<MaxMessage> record() async {
    final clip = VoiceInput(
      Uint8List.fromList(samples),
      protected: false,
      milliseconds: 8000,
    );
    await dark.dispatch(
      revision: dark.revision,
      text: '',
      inputs: [clip],
      deliver: (_, files) async {
        await repo.sendMedia(15, files);
      },
    );
    clip.bytes.fillRange(0, clip.bytes.length, 0);
    return (await db.messages(15)).single;
  }

  test(
    'After upload the audio can use the ACK URL without keeping local audio',
    () async {
      upload.fail = false;
      client.echoed.add({
        '_type': 'AUDIO',
        'audioId': 11,
        'url': 'https://a.oneme.ru/clip',
      });
      final sent = await record();
      expect(sent.status, MessageStatus.sent);
      expect(sent.attaches.single.downloadUrl, 'https://a.oneme.ru/clip');
      expect(sent.attaches.single.localPath, isNull);
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'Flat ACK preserves a matching audio URL without mixing other IDs',
    () async {
      upload.fail = false;
      client.ack = {
        'messageId': '9007199254740993',
        'chatId': '51',
        'sender': 7,
        'attachments': [
          {
            'type': 'audio',
            'fileId': '11',
            'url': 'https://evil.invalid/clip',
            'downloadUrl': 'https://a.oneme.ru/clip',
          },
          {
            '_type': 'AUDIO',
            'audioId': '12',
            'fileId': 11,
            'url': 'https://a.oneme.ru/wrong',
          },
          {
            '_type': 'AUDIO',
            'audioId': '0x0B',
            'fileId': 11,
            'url': 'https://a.oneme.ru/wrong',
          },
          {'_type': 'VIDEO', 'videoId': 11, 'url': 'https://a.oneme.ru/video'},
          {'_type': 'AUDIO', 'photoId': 11, 'url': 'https://a.oneme.ru/poster'},
        ],
      };
      final sent = await record();
      expect(sent.id, 9007199254740993);
      expect(sent.status, MessageStatus.sent);
      expect(sent.attaches.single.downloadUrl, 'https://a.oneme.ru/clip');
      expect(sent.attaches.single.localPath, isNull);
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'Nested string ACK with top-level voice attachments is usable',
    () async {
      upload.fail = false;
      client.ack = {
        'message': {'id': '501', 'chatId': 51, 'attaches': []},
        'attaches': [
          {
            '_type': 'AUDIO',
            'videoId': '11',
            'baseUrl': 'https://a.oneme.ru/a',
          },
        ],
      };
      final sent = await record();
      expect(sent.id, 501);
      expect(sent.attaches.single.downloadUrl, 'https://a.oneme.ru/a');
      expect(client.requests, hasLength(1));
    },
  );

  for (final conflict
      in <String, Object>{
        'chatId': 52,
        'sender': 8,
        'cid': 99,
        'messageId': '502',
      }.entries) {
    test(
      'Conflicting ACK ${conflict.key} cannot bind a voice or trigger retry',
      () async {
        upload.fail = false;
        client.ack = {
          conflict.key: conflict.value,
          'message': {
            'id': '501',
            'attachments': [
              {
                '_type': 'AUDIO',
                'audioId': '11',
                'url': 'https://a.oneme.ru/b',
              },
            ],
          },
        };
        final sent = await record();
        expect(sent.id, isNull);
        expect(sent.attaches.single.downloadUrl, isNull);
        expect(await db.dequeueOutbox(), isEmpty);
        expect(client.requests, hasLength(1));
      },
    );
  }

  test('History handles string metadata and skips a different chat', () async {
    final voice = {
      'id': '901',
      'chatId': '51',
      'sender': 9,
      'attachments': [
        {
          '_type': 'AUDIO',
          'audioId': '9007199254740993',
          'duration': '2010',
          'size': '534',
          'url': 'https://invalid.example/clip',
          'audioUrl': 'https://a.oneme.ru/clip',
        },
      ],
    };
    client.history.addAll([
      {...voice, 'id': 902, 'chatId': 52},
      voice,
    ]);
    await repo.syncHistory(15);
    await repo.syncHistory(15);
    final message = (await db.messages(15)).single;
    expect(message.id, 901);
    final audio = message.attaches.single;
    expect(audio.durationMs, 2010);
    expect(audio.size, 534);
    expect(audio.fileId, 9007199254740993);
    expect(audio.downloadUrl, 'https://a.oneme.ru/clip');
    expect(await db.messages(16), isEmpty);
  });

  test(
    'History repairs a pre-upgrade audio row without changing its owner',
    () async {
      await db.insertMessage(
        MaxMessage(
          id: 901,
          chatId: 15,
          senderId: 9,
          timeMs: 1,
          text: '',
          direction: MessageDirection.incoming,
        ),
      );
      final row = await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.audio,
          downloadUrl: 'https://a.oneme.ru/old',
          transcription: 'test',
        ),
        chatId: 15,
        messageServerId: 901,
      );
      Map<String, dynamic> voice(int sender, int audioId, String path) => {
        'id': '901',
        'chatId': 51,
        'sender': sender,
        'attaches': [
          {
            '_type': 'AUDIO',
            'audioId': '$audioId',
            'durationMs': '3000',
            'size': '52',
            'url': 'https://a.oneme.ru/$path',
          },
        ],
      };
      client.history.addAll([
        voice(10, 90, 'different-sender'),
        voice(9, 11, 'fresh'),
        voice(9, 12, 'different-audio'),
        voice(9, 11, 'file.darkm'),
      ]);
      await repo.syncHistory(15);
      final repaired = (await db.messages(15)).single.attaches.single;
      expect(repaired.rowId, row);
      expect(repaired.transcription, 'test');
      expect(repaired.fileId, 11);
      expect(repaired.downloadUrl, 'https://a.oneme.ru/fresh');
      expect(repaired.durationMs, 3000);
      expect(repaired.size, 52);
    },
  );

  test(
    'A history row without a cid updates only the original outgoing AUDIO',
    () async {
      upload.fail = false;
      final sent = await record();
      client.history.add({
        'id': '501',
        'chatId': 51,
        'sender': 7,
        'attaches': [
          {'_type': 'AUDIO', 'fileId': '11', 'url': 'https://a.oneme.ru/fresh'},
        ],
      });
      await repo.syncHistory(15);
      final refreshed = (await db.messages(15)).single;
      expect(refreshed.localId, sent.localId);
      expect(refreshed.attaches.single.downloadUrl, 'https://a.oneme.ru/fresh');
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'History repairs a linked voice without duplicating it or accepting unrelated URLs',
    () async {
      upload.fail = false;
      final sent = await record();
      expect(sent.attaches.single.downloadUrl, isNull);
      client.history.add({
        'id': '501',
        'sender': 7,
        'chatId': 51,
        'cid': client.requests.single.cid,
        'attachments': [
          {
            '_type': 'AUDIO',
            'audioId': '11',
            'audioUrl': 'https://a.oneme.ru/repaired',
          },
          {'_type': 'AUDIO', 'audioId': 12, 'url': 'https://a.oneme.ru/wrong'},
          {'_type': 'AUDIO', 'audioId': 11, 'url': 'https://example.com/bad'},
          {'_type': 'VIDEO', 'videoId': 11, 'url': 'https://a.oneme.ru/video'},
        ],
      });
      await repo.syncHistory(15);
      await repo.syncHistory(15);
      final refreshed = (await db.messages(15)).single;
      expect(refreshed.localId, sent.localId);
      expect(
        refreshed.attaches.single.downloadUrl,
        'https://a.oneme.ru/repaired',
      );
      expect(refreshed.attaches.single.localPath, isNull);
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'Failed clip survives retry and keeps its original bubble and cid',
    () async {
      final first = await record();
      final id = first.localId!;
      final path = first.attaches.single.localPath!;
      final cid = (await db.raw.query('messages')).single['cid'];
      expect(first.status, MessageStatus.failed);
      expect(first.attaches.single.durationMs, 8000);
      expect(await File(path).readAsBytes(), samples);
      expect(await db.dequeueOutbox(), isEmpty);
      await repo.stop();
      repo = repository();
      await repo.drainOutbox();
      expect(upload.uploads, hasLength(1));
      expect(await repo.retryFailed(15, id), isFalse);
      expect(await File(path).readAsBytes(), samples);
      expect(client.requests, isEmpty);
      expect(await db.dequeueOutbox(), isEmpty);
      upload.fail = false;
      client.echoed.add({
        '_type': 'AUDIO',
        'audioId': 11,
        'url': 'https://a.oneme.ru/retry',
      });
      expect(await repo.retryFailed(15, id), isTrue);
      await repo.drainOutbox();
      expect(upload.uploads, [samples, samples, samples]);
      expect(client.requests.single.cid, cid);
      expect(client.requests.single.attaches!.single['_type'], 'AUDIO');
      final sent = (await db.messages(15)).single;
      expect(sent.localId, id);
      expect(sent.status, MessageStatus.sent);
      expect(sent.attaches.single.downloadUrl, 'https://a.oneme.ru/retry');
      expect(sent.attaches.single.localPath, isNull);
      expect(await File(path).exists(), isFalse);
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  test(
    '13022 lost clip and truncated cache never send an empty message',
    () async {
      final first = await record();
      final file = File(first.attaches.single.localPath!);
      await file.delete();
      for (final data in [
        null,
        [1, 2],
      ]) {
        if (data != null) await file.writeAsBytes(data);
        await expectLater(
          repo.retryFailed(15, first.localId!),
          throwsA(isA<VoiceRecordingMissing>()),
        );
      }
      expect(upload.uploads, hasLength(1));
      expect(client.requests, isEmpty);
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(15)).single.status, MessageStatus.failed);
    },
  );

  test('Double tap produces only one upload and one submission', () async {
    final id = (await record()).localId!;
    upload.fail = false;
    upload.hold = Completer<void>();
    final retry = repo.retryFailed(15, id);
    await upload.retryStarted.future.timeout(const Duration(seconds: 3));
    expect(await repo.retryFailed(15, id), isFalse);
    expect(await db.dequeueOutbox(), isEmpty);
    upload.hold!.complete();
    expect(await retry, isTrue);
    await repo.drainOutbox();
    expect(upload.uploads, hasLength(2));
    expect(client.requests, hasLength(1));
  });

  test(
    'No upload to a different chat, profile or protected destination',
    () async {
      final id = (await record()).localId!;
      upload.fail = false;
      expect(await repo.retryFailed(16, id), isFalse);
      client.myProfileId = 99;
      expect(await repo.retryFailed(15, id), isFalse);
      client.myProfileId = 7;
      await dark.configure(dark.revision, 'fixture');
      expect(await repo.retryFailed(15, id, confirmHeld: true), isFalse);
      await dark.configure(dark.revision, null);
      expect(await repo.retryFailed(15, id), isFalse);
      expect(upload.uploads, hasLength(1));
      expect(client.requests, isEmpty);
      expect(await repo.retryFailed(15, id, confirmHeld: true), isTrue);
      await repo.drainOutbox();
      expect(client.requests, hasLength(1));
    },
  );

  test('Never sends or deletes a path outside the recording cache', () async {
    final first = await record();
    final a = first.attaches.single;
    final folder = await cache.createTemp('other-');
    final other = File(p.join(folder.path, p.basename(a.localPath!)));
    await other.writeAsBytes(samples);
    await db.updateAttach(a.rowId!, localPath: other.path);
    await expectLater(
      repo.retryFailed(15, first.localId!),
      throwsA(isA<VoiceRecordingMissing>()),
    );
    expect(await other.readAsBytes(), samples);
    expect(upload.uploads, hasLength(1));
    expect(client.requests, isEmpty);
  });

  test(
    'An uploaded clip retries only message delivery without local bytes',
    () async {
      upload.fail = false;
      client.refuse = true;
      final first = await record();
      expect(first.status, MessageStatus.failed);
      expect(first.attaches.single.localPath, isNull);
      expect(await cache.list().isEmpty, isTrue);
      client.refuse = false;
      expect(await repo.retryFailed(15, first.localId!), isTrue);
      await repo.drainOutbox();
      expect(client.requests, hasLength(2));
      expect(client.requests.first.cid, client.requests.last.cid);
      expect(upload.uploads, hasLength(1));
    },
  );
}
