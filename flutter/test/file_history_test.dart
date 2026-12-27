import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/data/repositories/media_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _History extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
  final rows = <Map<String, dynamic>>[];
  final media = <Map<String, dynamic>>[];
  int? mediaChat;

  @override
  Future<Map<String, dynamic>> chatMedia({
    required int chatId,
    int? messageId,
    List<String> attachTypes = const ['PHOTO', 'VIDEO'],
    int forward = 50,
    int backward = 0,
  }) async {
    mediaChat = chatId;
    return {'attaches': media};
  }

  @override
  Future<List<Map<String, dynamic>>> chatHistory(
    int chatId, {
    int? fromTimeMs,
    int count = 50,
  }) async => rows;
}

Map<String, dynamic> _message(int id, List<int> files) => {
  'id': id,
  'chatId': 51,
  'sender': 9,
  'time': id,
  'text': 'caption $id',
  'attaches': [
    for (final file in files)
      {'_type': 'FILE', 'fileId': '$file', 'name': 'voice.darkm'},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late AppDatabase db;
  late _History client;
  late MessagesRepository repo;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorage();
    await storage.writeMyUserId(7);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
    client = _History();
    repo = MessagesRepository(
      db: db,
      storage: storage,
      client: client,
      logger: Logger(level: Level.off),
    );
  });

  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await db.close();
  });

  test('history only reads attachments for the requested window', () async {
    await db.raw.execute('''
      WITH RECURSIVE seq(n) AS (
        VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n < 1100
      )
      INSERT INTO messages(id, local_id, chat_id, text, time_ms, direction)
        SELECT n, 'm'||n, 15, '', n, 'incoming' FROM seq
    ''');
    // A malformed attachment outside the window must never reach Dart.
    await db.raw.insert('attachments', {
      'chat_id': 15,
      'message_local_id': 'm1',
      'message_server_id': 'invalid',
      'type': 'FILE',
      'created_at': 0,
    });
    await db.raw.execute('''
      INSERT INTO attachments(
        message_local_id, message_server_id, chat_id, type, file_id, created_at
      ) VALUES
        ('m1100', NULL, 15, 'FILE', 7, 0),
        (NULL, 1100, 15, 'FILE', 8, 0),
        ('m1100', 1100, 15, 'FILE', 9, 0),
        ('m1100', 1100, 16, 'FILE', 10, 0),
        (NULL, 101, 15, 'FILE', 11, 0),
        ('m600', NULL, 15, 'FILE', 12, 0)
    ''');
    final latest = await db.messages(15, limit: 1);
    expect(latest.single.attaches.map((a) => a.fileId), [7, 8, 9]);

    // Both keys are present on 1000 messages, exceeding 999 bind variables.
    final history = await db.messages(15, limit: 1000);
    expect(history.first.id, 101);
    expect(history.last.id, 1100);
    final ids = history.expand((m) => m.attaches).map((a) => a.fileId);
    expect(ids, [11, 12, 7, 8, 9]);
  });

  test(
    'three history refreshes do not append FILE rows or merge separate sends',
    () async {
      client.rows.addAll([
        _message(501, [4]),
        _message(502, [4, 5, 6]),
        _message(503, [4]),
      ]);
      await repo.syncHistory(15);
      await Future.wait([repo.syncHistory(15), repo.syncHistory(15)]);
      final messages = await db.messages(15);
      expect(messages.map((m) => m.attaches.map((a) => a.fileId)), [
        [4],
        [4, 5, 6],
        [4],
      ]);
      expect(messages.map((m) => m.text), [
        'caption 501',
        'caption 502',
        'caption 503',
      ]);
      expect(await db.raw.query('attachments'), hasLength(5));
    },
  );

  test(
    'Gallery refresh uses the server chat, filters foreign rows and refreshes signed links',
    () async {
      final gallery = MediaRepository(client: client, db: db);
      client.media.addAll([
        {
          '_type': 'PHOTO',
          'chatId': '51',
          'photoId': 7,
          'messageId': '500',
          'url': 'https://i.oneme.ru/old',
        },
        {'_type': 'VIDEO', 'chatId': 51, 'videoId': 7, 'messageId': 500},
        {'_type': 'PHOTO', 'chatId': 63, 'photoId': 9, 'messageId': 500},
      ]);
      await gallery.syncChatMedia(15);
      expect(client.mediaChat, 51);
      client.media.first['url'] = 'https://i.oneme.ru/new';
      final files = await gallery.syncChatMedia(15);
      expect(files, hasLength(2));
      expect(
        files.singleWhere((a) => a.type == MaxAttachType.photo).downloadUrl,
        'https://i.oneme.ru/new',
      );
      expect(await db.raw.query('attachments'), hasLength(2));
    },
  );

  test(
    'Stable IDs deduplicate by type and message without dropping different photos',
    () async {
      final album = <Map<String, dynamic>>[
        {'_type': 'PHOTO', 'photoId': '4', 'url': 'https://i.oneme.ru/a'},
        {'_type': 'FILE', 'fileId': 4, 'name': 'voice.darkm'},
        {'_type': 'PHOTO', 'photoId': 5},
        {'_type': 'VIDEO', 'videoId': 4},
      ];
      client.rows.add({..._message(501, []), 'attaches': album});
      await repo.syncHistory(15);
      final first = (await db.messages(15)).single.attaches.first;
      await db.updateAttach(first.rowId!, localPath: 'cached.jpg');
      album.first['url'] = 'https://i.oneme.ru/b';
      await Future.wait([repo.syncHistory(15), repo.syncHistory(15)]);
      final files = (await db.messages(15)).single.attaches;
      expect(files.map((f) => f.fileId), [4, 4, 5, 4]);
      expect(files.first.rowId, first.rowId);
      expect(files.first.localPath, 'cached.jpg');
      expect(files.first.downloadUrl, 'https://i.oneme.ru/b');
      expect(await db.raw.query('attachments'), hasLength(4));
    },
  );

  test(
    'Confirmed photo echo preserves original link on conflicting or incomplete metadata',
    () async {
      await db.insertMessage(
        const MaxMessage(
          id: 501,
          chatId: 15,
          senderId: 7,
          text: '',
          timeMs: 501,
          direction: MessageDirection.outgoing,
          localId: 'local',
        ),
        cid: 9,
      );
      final row = await db.insertAttach(
        const MaxAttach(
          type: MaxAttachType.photo,
          token: 't',
          fileId: 7,
          downloadUrl: 'https://i.oneme.ru/full',
        ),
        chatId: 15,
        messageLocalId: 'local',
        messageServerId: 501,
      );
      for (final item in [
        {'photoId': 8, 'photoToken': 't', 'url': 'https://i.oneme.ru/other'},
        {'photoId': 7, 'photoToken': 'wrong', 'url': 'https://i.oneme.ru/no'},
        {
          'photoId': 7,
          'photoToken': 't',
          'url': 'https://untrusted.example/image',
        },
        {'photoId': 7, 'thumbnailUrl': 'https://i.oneme.ru/small'},
      ]) {
        client.rows
          ..clear()
          ..add({
            ..._message(501, []),
            'sender': 7,
            'cid': 9,
            'attaches': [
              {'_type': 'PHOTO', ...item},
            ],
          });
        await repo.syncHistory(15);
      }
      final photo = (await db.messages(15)).single.attaches.single;
      expect(photo.rowId, row);
      expect(photo.fileId, 7);
      expect(photo.token, 't');
      expect(photo.downloadUrl, 'https://i.oneme.ru/full');
      expect(photo.thumbnailUrl, 'https://i.oneme.ru/small');
    },
  );

  test(
    'refresh updates remote metadata only for the same message and sender',
    () async {
      client.rows.add(_message(501, [4]));
      await repo.syncHistory(15);
      final id = (await db.attachesForServer(501)).single.rowId!;
      await db.updateAttach(
        id,
        localPath: 'cache.darkm',
        status: MaxAttachStatus.downloaded,
        progress: 1,
      );
      await db.setAttachTranscription(id, 'saved locally');
      await db.updateMessageEdit(501, 'edited caption', 550);
      final current = _message(501, [4]);
      current['attaches'].single.addAll({
        'size': '327',
        'name': 'correct.darkm',
        'token': 'refreshed',
        'mimeType': 'application/octet-stream',
      });
      client.rows
        ..clear()
        ..add(current)
        ..add({
          ..._message(501, [4]),
          'sender': 55,
        })
        ..add({
          ..._message(501, [4]),
          'attaches': [
            {'type': 'FILE', 'fileId': 4, 'name': 'plaintext.mp3', 'token': ''},
          ],
        });
      await repo.syncHistory(15);
      final message = (await db.messages(15)).single;
      expect(message.text, 'edited caption');
      final file = message.attaches.single;
      expect(file.rowId, id);
      expect(file.localPath, 'cache.darkm');
      expect(file.status, MaxAttachStatus.downloaded);
      expect(file.progress, 1);
      expect(file.transcription, 'saved locally');
      expect(file.size, 327);
      expect(file.fileName, 'correct.darkm');
      expect(file.token, 'refreshed');
      expect(file.mimeType, 'application/octet-stream');
    },
  );

  test(
    'old duplicates show once, with cached bytes and the latest signed link',
    () async {
      client.rows.add(_message(501, [4]));
      await repo.syncHistory(15);
      final first = (await db.raw.query('attachments')).single;
      final cached = await db.raw.insert('attachments', {
        ...first,
        'rowid_pk': null,
        'local_path': 'cache.darkm',
        'status': 'downloaded',
      });
      await db.raw.insert('attachments', {
        ...first,
        'rowid_pk': null,
        'download_url': 'https://a.oneme.ru/t?sig=test',
      });
      await repo.syncHistory(15);
      for (final file in [
        (await db.messages(15)).single.attaches.single,
        (await db.attachesForServer(501)).single,
        (await db.attachesForChat(15)).single,
      ]) {
        expect(file.rowId, cached);
        expect(file.status, MaxAttachStatus.downloaded);
        expect(file.localPath, 'cache.darkm');
        expect(file.downloadUrl, 'https://a.oneme.ru/t?sig=test');
      }
      expect(await db.raw.query('attachments'), hasLength(3));
    },
  );

  test(
    'local uploads and retries keep their own rows, paths and tokens',
    () async {
      await db.insertMessage(
        const MaxMessage(
          id: 501,
          chatId: 15,
          senderId: 7,
          text: 'sent',
          timeMs: 501,
          direction: MessageDirection.outgoing,
          localId: 'outgoing',
        ),
      );
      for (final name in ['a', 'b']) {
        await db.insertAttach(
          MaxAttach(
            type: MaxAttachType.file,
            fileId: 4,
            token: name,
            localPath: name,
          ),
          chatId: 15,
          messageLocalId: 'outgoing',
          messageServerId: 501,
        );
      }
      client.rows.add({
        ..._message(501, [4]),
        'sender': 7,
      });
      await repo.syncHistory(15);
      final files = (await db.messages(15)).single.attaches;
      expect(files.map((a) => a.localPath), ['a', 'b']);
      expect(files.map((a) => a.token), ['a', 'b']);
      expect(await db.attachesForLocal('outgoing'), hasLength(2));
      expect(await db.raw.query('attachments'), hasLength(2));
    },
  );

  test('a name, another chat or another type cannot identify a FILE', () async {
    const file = MaxAttach(type: MaxAttachType.file, fileName: 'same.dat');
    Future<int> insert(MaxAttach a, [int chat = 15]) =>
        db.insertAttach(a, chatId: chat, messageServerId: 501);
    await insert(file);
    await insert(file);
    await insert(file.copyWith(fileId: 3));
    await insert(file.copyWith(fileId: 3), 16);
    await insert(const MaxAttach(type: MaxAttachType.audio, fileId: 3));
    expect(await db.attachesForChat(15), hasLength(4));
    expect(await db.attachesForChat(16), hasLength(1));
    expect(await db.attachesForServer(501), hasLength(5));
  });
}
