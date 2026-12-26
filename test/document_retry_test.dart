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
import 'package:maxim_messenger/data/max/models/incoming_message.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/data/repositories/retry_file.dart';
import 'package:maxim_messenger/data/repositories/upload_repository.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Client extends Fake implements MaxClient {
  @override
  int myProfileId = 7;
  @override
  MaxConnectionState currentState = MaxConnectionState.connected;
  final states = StreamController<MaxConnectionState>.broadcast(sync: true);
  @override
  Stream<MaxConnectionState> get connectionState => states.stream;
  @override
  Stream<IncomingMessage> get incomingStream => const Stream.empty();
  @override
  Stream<List<dynamic>> get syncedChatsStream => const Stream.empty();
  @override
  List<dynamic>? get lastSyncedChats => null;

  void emitConnected() {
    currentState = MaxConnectionState.connected;
    states.add(currentState);
  }

  final accepted = Completer<void>();
  bool dropFirstAck = false;
  List<Map<String, dynamic>>? echoed;

  final sends =
      <
        ({
          int? cid,
          int? chat,
          int? reply,
          String text,
          List<Map<String, Object?>>? files,
        })
      >[];
  @override
  Future<Map<String, dynamic>> sendMessage({
    int? chatId,
    int? peerUserId,
    required String text,
    List<Map<String, Object?>>? attaches,
    int? replyToId,
    int? cid,
  }) async {
    sends.add((
      cid: cid,
      chat: chatId,
      reply: replyToId,
      text: text,
      files: attaches,
    ));
    if (dropFirstAck && sends.length == 1) {
      currentState = MaxConnectionState.reconnecting;
      states.add(currentState);
      throw const MaxNotConnected('lost ack');
    }
    if (!accepted.isCompleted) accepted.complete();
    return {
      'message': {'id': 501, if (echoed != null) 'attaches': echoed},
    };
  }
}

class _Upload extends Fake implements UploadRepository {
  _Upload(this.db);
  @override
  final AppDatabase db;
  final calls =
      <({String? name, String? mime, List<int> body, UploadInput input})>[];
  final failures = <int, Exception>{1: const MaxNotConnected('offline')};
  void Function()? afterUpload;

  @override
  Future<MaxAttach> upload(
    UploadInput input,
    int attachRowId, {
    void Function(double progress)? onProgress,
  }) async {
    calls.add((
      name: input.fileName,
      mime: input.mimeType,
      body: await File(input.path).readAsBytes(),
      input: input,
    ));
    final failure = failures[calls.length];
    if (failure != null) throw failure;
    final photo = input.type == MaxAttachType.photo;
    final token = photo ? 'image-${calls.length}' : null;
    final id = photo ? null : 100 + calls.length;
    await db.updateAttach(
      attachRowId,
      status: MaxAttachStatus.uploaded,
      fileId: id,
      token: token,
    );
    afterUpload?.call();
    return MaxAttach(
      rowId: attachRowId,
      type: input.type,
      status: MaxAttachStatus.uploaded,
      fileId: id,
      token: token,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  late AppDatabase db;
  late Directory root;
  late File doc;
  late _Client client;
  late _Upload upload;
  late MessagesRepository repo;
  late SecureStorage storage;
  const binding = 'maxim_dm_v1_7_chat_15';
  Future<void> open() async {
    db = await AppDatabase.openAt(p.join(root.path, 'test.db'));
    upload = _Upload(db);
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      uploader: upload,
      voiceCache: () async => root,
      retryDelay: const Duration(minutes: 1),
      logger: Logger(level: Level.off),
    );
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    storage = SecureStorage();
    await storage.writeMyUserId(7);
    root = await Directory.systemTemp.createTemp('maxim-doc-');
    doc = await File(
      p.join(root.path, 'sample.png'),
    ).writeAsBytes([1, 2, 3, 4]);
    client = _Client();
    await open();
    await db.upsertChat(const MaxChat(id: 15, serverChatId: 51, isGroup: true));
  });
  tearDown(() async {
    await repo.stop();
    await client.states.close();
    await db.close();
    await root.delete(recursive: true);
  });
  UploadInput file(File f) => UploadInput(
    path: f.path,
    type: MaxAttachType.file,
    mimeType: 'image/png',
    fileName: p.basename(f.path),
  );
  Future<MaxMessage> send() =>
      repo.sendMedia(15, [file(doc)], text: 'caption', replyToId: 33);

  Future<void> reconnectAndWait() async {
    client.emitConnected();
    client.emitConnected();
    // Do not wake the outbox from this test. Wait for the event-driven RPC
    // first, then join the active drain to observe the committed SQLite state.
    await client.accepted.future.timeout(const Duration(seconds: 5));
    await repo.drainOutbox();
  }

  test(
    'A single pasted photo gets an ACK source after losing its temporary path',
    () async {
      client.echoed = [
        {'type': 'PHOTO', 'photoId': '45', 'url': 'https://i.oneme.ru/45'},
      ];
      upload.failures.clear();
      final result = await repo.sendMedia(15, [PastedPhotoInput(doc.path)]);
      expect(result.status, MessageStatus.sent);
      final photo = (await db.messages(15)).single.attaches.single;
      expect(photo.localPath, isNull);
      expect(photo.token, 'image-1');
      expect(photo.fileId, 45);
      expect(photo.downloadUrl, 'https://i.oneme.ru/45');
      expect(client.sends, hasLength(1));
    },
  );

  test(
    'A reordered photo album uses the exact token and ignores unbound echoes',
    () async {
      client.echoed = [
        {
          'type': 'PHOTO',
          'photoId': 45,
          'photoToken': 'image-2',
          'url': 'https://i.oneme.ru/45',
        },
        {'type': 'PHOTO', 'photoId': 23, 'url': 'https://i.oneme.ru/unbound'},
        {
          'type': 'PHOTO',
          'photoId': 11,
          'photoToken': 'unknown',
          'url': 'https://i.oneme.ru/other',
        },
      ];
      upload.failures.clear();
      final source = UploadInput.fromPath(doc.path);
      await repo.sendMedia(15, [source, source]);
      final photos = (await db.messages(15)).single.attaches;
      expect(photos.map((a) => a.token), ['image-1', 'image-2']);
      expect(photos.map((a) => a.fileId), [null, 45]);
      expect(photos.map((a) => a.downloadUrl), [null, 'https://i.oneme.ru/45']);
      expect(photos.last.localPath, doc.path);
    },
  );

  test(
    'Restart only resets interrupted downloads, leaving retries and cached files alone',
    () async {
      for (final status in [
        MaxAttachStatus.downloading,
        MaxAttachStatus.downloaded,
        MaxAttachStatus.waiting,
      ]) {
        await db.insertAttach(
          MaxAttach(
            type: MaxAttachType.file,
            fileName: 'test.darkm',
            status: status,
            progress: .6,
            localPath: doc.path,
          ),
          chatId: 15,
          messageServerId: 501,
        );
      }
      await repo.stop();
      await db.close();
      await open();
      final files = await db.attachesForServer(501);
      expect(files.map((a) => a.status), [
        MaxAttachStatus.idle,
        MaxAttachStatus.downloaded,
        MaxAttachStatus.waiting,
      ]);
      expect(files.map((a) => a.progress), [0, .6, .6]);
      expect(files.map((a) => a.localPath), everyElement(doc.path));
    },
  );

  test(
    'offline shared photo waits for LOGIN and survives reopening the app',
    () async {
      client.currentState = MaxConnectionState.reconnecting;
      await repo.start();
      final dir = await Directory(
        p.join(root.path, 'incoming_share', 'pending-batch', '0'),
      ).create(recursive: true);
      final photo = await doc.copy(p.join(dir.path, 'picture.png'));
      final pending = await repo.sendMedia(15, [
        UploadInput.fromPath(photo.path),
      ]);
      expect(upload.calls, isEmpty);
      expect(client.sends, isEmpty);
      expect(pending.status, MessageStatus.pending);
      expect(pending.attaches.single.status, MaxAttachStatus.waiting);
      final cid = await db.pendingOutboxCid(pending.localId!, 15, 7);
      await repo.stop();
      await db.close();
      await open();
      upload.failures.clear();
      await repo.start();
      await reconnectAndWait();
      expect(upload.calls.single.body, [1, 2, 3, 4]);
      expect(client.sends.single.files!.single['_type'], 'PHOTO');
      expect(client.sends.single.cid, cid);
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(15)).single.status, MessageStatus.sent);
    },
  );

  test(
    'one reconnect resumes a mixed album without resending accepted items',
    () async {
      await repo.start();
      await repo.drainOutbox();
      final video = await File(
        p.join(root.path, 'movie.mp4'),
      ).writeAsBytes([6, 7]);
      final audio = await File(
        p.join(root.path, 'song.m4a'),
      ).writeAsBytes([8, 9]);
      upload.failures
        ..clear()
        ..[2] = const MaxNotConnected('drop while uploading photo');
      final result = await repo.sendMedia(
        15,
        [
          file(doc),
          UploadInput.fromPath(doc.path),
          UploadInput(
            path: video.path,
            type: MaxAttachType.videoMsg,
            fileName: 'movie.mp4',
            mimeType: 'video/mp4',
            width: 320,
            height: 320,
            durationMs: 6800,
          ),
          UploadInput.fromPath(audio.path),
        ],
        text: 'album',
        replyToId: 99,
      );
      expect(result.status, MessageStatus.pending);
      final cid = await db.pendingOutboxCid(result.localId!, 15, 7);
      expect(cid, isNotNull);
      expect(client.sends, isEmpty);
      expect(
        result.attaches
            .skip(1)
            .every(
              (a) =>
                  a.status == MaxAttachStatus.waiting && a.retryDigest != null,
            ),
        isTrue,
      );
      await reconnectAndWait();
      expect(upload.calls.map((a) => a.input.type), [
        MaxAttachType.file,
        MaxAttachType.photo,
        MaxAttachType.photo,
        MaxAttachType.videoMsg,
        MaxAttachType.audio,
      ]);
      expect(upload.calls[3].input.width, 320);
      expect(upload.calls[3].input.height, 320);
      expect(upload.calls[3].input.durationMs, 6800);
      expect(upload.calls[4].body, [8, 9]);
      final sent = client.sends.single;
      expect(sent.cid, cid);
      expect(sent.reply, 99);
      expect(sent.text, 'album');
      expect(sent.files, [
        {'_type': 'FILE', 'fileId': 101},
        {'_type': 'PHOTO', 'photoToken': 'image-3'},
        {'_type': 'VIDEO', 'videoType': 1, 'videoId': 104, 'duration': 6800},
        {'_type': 'AUDIO', 'audioId': 105},
      ]);
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(15)).single.status, MessageStatus.sent);
      expect(await audio.exists(), isTrue);
      expect(await video.exists(), isTrue);
      expect(await doc.exists(), isTrue);
    },
  );

  test(
    'an interrupted final send retries only the same message with its original token',
    () async {
      client.dropFirstAck = true;
      await repo.start();
      await repo.drainOutbox();
      upload.failures.clear();
      final result = await repo.sendMedia(15, [UploadInput.fromPath(doc.path)]);
      expect(result.status, MessageStatus.pending);
      await doc.delete();
      await reconnectAndWait();
      expect(upload.calls, hasLength(1));
      expect(client.sends, hasLength(2));
      expect(client.sends.last.cid, client.sends.first.cid);
      expect(client.sends.last.files, client.sends.first.files);
      expect((await db.messages(15)).single.status, MessageStatus.sent);
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );

  for (final voice in [false, true]) {
    test(
      'temporary ${voice ? "recording" : "paste"} survives offline send and is released after retry',
      () async {
        final dark = DarkChat(
          binding: () async => binding,
          cache: () async => root,
        );
        addTearDown(dark.dispose);
        await dark.ready;
        final bytes = Uint8List.fromList([1, 42, 3]);
        await dark.dispatch(
          revision: dark.revision,
          text: '',
          inputs: [
            voice
                ? VoiceInput(bytes, protected: false, milliseconds: 3500)
                : ClipboardImageInput(bytes, protected: false),
          ],
          deliver: (_, files) async {
            await repo.sendMedia(15, files);
          },
        );
        final pending = (await db.messages(15)).single;
        final temp = File(pending.attaches.single.localPath!);
        expect(pending.status, MessageStatus.pending);
        expect(await temp.readAsBytes(), bytes);
        await repo.drainOutbox();
        expect(upload.calls.last.body, bytes);
        final payload = client.sends.single.files!.single;
        expect(payload['_type'], voice ? 'AUDIO' : 'PHOTO');
        if (voice) expect(payload['duration'], 3500);
        expect(
          (await db.messages(15)).single.attaches.single.localPath,
          isNull,
        );
        expect(await temp.exists(), isFalse);
      },
    );
  }

  const resend = 'maxim-resend-4412983b-30d0-467d-94d5-9b388da55531';
  for (final voice in [false, true]) {
    test(
      'resending ${voice ? "voice.aac" : "video.mp4"} retains only the snapshot until acknowledgement',
      () async {
        final dir = await Directory(p.join(root.path, resend)).create();
        final name = voice ? 'voice.aac' : 'video.mp4';
        final copy = await doc.copy(p.join(dir.path, name));
        final input = ResentFileInput(
          path: copy.path,
          fileName: name,
          type: voice ? MaxAttachType.audio : MaxAttachType.video,
          mimeType: voice ? 'audio/aac' : 'video/mp4',
          durationMs: 2000,
        );
        final pending = await repo.sendMedia(15, [input]);
        expect(pending.status, MessageStatus.pending);
        expect(input.retained, isTrue);
        expect(await copy.exists(), isTrue);
        await repo.drainOutbox();
        expect(upload.calls.last.body, await doc.readAsBytes());
        expect(upload.calls.last.name, name);
        expect(upload.calls.last.input.durationMs, 2000);
        expect(
          client.sends.single.files!.single['_type'],
          voice ? 'AUDIO' : 'VIDEO',
        );
        expect(
          (await db.messages(15)).single.attaches.single.localPath,
          isNull,
        );
        expect(await dir.exists(), isFalse);
        expect(await doc.exists(), isTrue);
      },
    );
  }

  test('resend cleanup refuses similarly named user directories', () async {
    final external = await Directory(
      p.join(root.path, 'user', resend),
    ).create(recursive: true);
    final file = await doc.copy(p.join(external.path, 'video.mp4'));
    await ResentFileInput.remove(file, root);
    expect(await file.exists(), isTrue);
    await ResentFileInput.remove(doc, root);
    expect(await doc.exists(), isTrue);
  });

  test(
    'a photo replaced with same-size bytes cannot be sent on reconnect',
    () async {
      await repo.sendMedia(15, [
        UploadInput.fromPath(doc.path),
      ], text: 'caption');
      await doc.writeAsBytes([9, 9, 9, 9]);
      await repo.drainOutbox();
      expect(client.sends, isEmpty);
      expect(upload.calls, hasLength(1));
      expect((await db.messages(15)).single.status, MessageStatus.failed);
      expect(await doc.exists(), isTrue);
    },
  );

  test('a manual retry after a photo refusal preserves its type', () async {
    upload.failures[1] = const UploadError(
      'refused',
      issue: UploadIssue.processing,
    );
    final result = await repo.sendMedia(15, [UploadInput.fromPath(doc.path)]);
    expect(result.status, MessageStatus.failed);
    expect(await db.dequeueOutbox(), isEmpty);
    expect(await repo.retryFailed(15, result.localId!), isTrue);
    await repo.drainOutbox();
    expect(client.sends.single.files!.single['_type'], 'PHOTO');
    expect(upload.calls, hasLength(2));
  });

  test('old session cannot queue text or files for another owner', () async {
    await storage.writeMyUserId(22);
    await expectLater(repo.sendText(15, 'draft'), throwsA(isA<MaxError>()));
    await expectLater(send(), throwsA(isA<MaxError>()));
    expect(await db.messages(15), isEmpty);
    expect(upload.calls, isEmpty);
    expect(client.sends, isEmpty);
  });

  test('a disposed session cannot add messages to its old outbox', () async {
    await repo.stop();
    await expectLater(repo.sendText(15, 'draft'), throwsA(isA<MaxError>()));
    await expectLater(send(), throwsA(isA<MaxError>()));
    expect(await db.messages(15), isEmpty);
    expect(upload.calls, isEmpty);
    expect(client.sends, isEmpty);
  });

  test('switching after upload blocks the final message submission', () async {
    upload.failures.clear();
    upload.afterUpload = () => client.myProfileId = 22;
    final result = await send();
    expect(result.status, MessageStatus.failed);
    expect(upload.calls, hasLength(1));
    expect(client.sends, isEmpty);
  });

  test('Resumes only unfinished documents after reopening SQLite', () async {
    final second = await File(
      p.join(root.path, 'second.png'),
    ).writeAsBytes([5, 6, 7]);
    final third = await File(
      p.join(root.path, 'third.png'),
    ).writeAsBytes([9, 8, 7]);
    upload.failures
      ..clear()
      ..[2] = const MaxTimeout('timeout');
    final pending = await repo.sendMedia(
      15,
      [file(doc), file(second), file(third)],
      text: 'caption',
      replyToId: 33,
    );
    expect(pending.status, MessageStatus.pending);
    expect(client.sends, isEmpty);
    final cid = await db.pendingOutboxCid(pending.localId!, 15, 7);
    expect(cid, isNotNull);
    await doc.delete();
    await repo.stop();
    await db.close();
    await open();
    upload.failures.clear();
    await repo.drainOutbox();
    expect(upload.calls.map((c) => c.name), ['second.png', 'third.png']);
    expect(upload.calls.first.mime, 'image/png');
    expect(upload.calls.first.body, [5, 6, 7]);
    expect(client.sends.single.cid, cid);
    expect(client.sends.single.chat, 51);
    expect(client.sends.single.reply, 33);
    expect(client.sends.single.text, 'caption');
    expect(client.sends.single.files, hasLength(3));
    expect(
      (await db.attachesForServer(501)).every((a) => a.retryDigest == null),
      isTrue,
    );
    expect(await db.dequeueOutbox(), isEmpty);
    expect((await db.messages(15)).single.status, MessageStatus.sent);
  });
  test(
    'A rejection needs an explicit retry and does not store private details',
    () async {
      upload.failures[1] = const UploadError(
        'secret',
        issue: UploadIssue.http,
        httpStatus: 403,
      );
      final result = await send();
      expect(result.status, MessageStatus.failed);
      await repo.drainOutbox();
      expect(upload.calls, hasLength(1));
      expect(await db.dequeueOutbox(), isEmpty);
      expect(result.attaches.single.httpStatus, 403);
      expect(result.attaches.single.uploadIssue, UploadIssue.http);
      expect(
        (await db.raw.query('attachments')).toString(),
        isNot(contains('secret')),
      );
      final attempts = await Future.wait([
        repo.retryFailed(15, result.localId!),
        repo.retryFailed(15, result.localId!),
      ]);
      expect(attempts.where((a) => a), hasLength(1));
      await repo.drainOutbox();
      expect(upload.calls, hasLength(2));
      expect(client.sends.single.files!.single['fileId'], 102);
      expect((await db.messages(15)).single.status, MessageStatus.sent);
    },
  );
  for (final mode in ['missing', 'replaced']) {
    test(
      'No caption or bytes escape when the selected file is $mode',
      () async {
        await send();
        if (mode == 'missing') {
          await doc.delete();
        } else {
          await doc.writeAsBytes([4, 3, 2, 1]);
        }
        await repo.drainOutbox();
        expect(upload.calls, hasLength(1));
        expect(client.sends, isEmpty);
        expect(await db.dequeueOutbox(), isEmpty);
        final failed = (await db.messages(15)).single;
        expect(failed.status, MessageStatus.failed);
        expect(failed.attaches.single.uploadIssue, UploadIssue.missing);
      },
    );
  }
  test('v12 migration preserves legacy file rows without granting retry', () async {
    final path = p.join(root.path, 'v12.db');
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 12,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE attachments (rowid_pk INTEGER PRIMARY KEY, '
            'message_local_id TEXT, file_name TEXT, type TEXT, status TEXT, size_bytes INTEGER)',
          );
          await db.execute(
            "INSERT INTO attachments VALUES(1, 'old', 'legacy.png', 'FILE', 'failed', 4)",
          );
        },
      ),
    );
    await old.close();
    final migrated = await AppDatabase.openAt(path);
    try {
      final row = (await migrated.attachesForLocal('old')).single;
      expect(row.fileName, 'legacy.png');
      expect(row.status, MaxAttachStatus.failed);
      expect(row.retryDigest, isNull);
      final columns = await migrated.raw.rawQuery(
        'PRAGMA table_info(attachments)',
      );
      expect(
        columns.map((c) => c['name']),
        containsAll(['retry_digest', 'upload_issue', 'http_status']),
      );
    } finally {
      await migrated.close();
    }
  });
  test('Legacy failed files require fresh selection', () async {
    upload.failures[1] = const UploadError('failed');
    final result = await send();
    await db.raw.update('attachments', {'retry_digest': null});
    await expectLater(
      repo.retryFailed(15, result.localId!),
      throwsA(isA<RetryFileMissing>()),
    );
    expect(await db.dequeueOutbox(), isEmpty);
    expect(upload.calls, hasLength(1));
  });
  test(
    'A different account or enabled protection cannot release an ordinary file',
    () async {
      final pending = await send();
      client.myProfileId = 22;
      await repo.drainOutbox();
      expect(upload.calls, hasLength(1));
      client.myProfileId = 7;
      await const FlutterSecureStorage().write(key: binding, value: 'enabled');
      await repo.drainOutbox();
      expect(await db.dequeueOutbox(), isEmpty);
      expect((await db.messages(15)).single.status, MessageStatus.held);
      expect(
        await repo.retryFailed(15, pending.localId!, confirmHeld: true),
        isFalse,
      );
      expect(upload.calls, hasLength(1));
      expect(client.sends, isEmpty);
    },
  );
  test('Retry uses only the encrypted file prepared by Dark Message', () async {
    final dark = DarkChat(
      binding: () async => binding,
      cache: () async => root,
    );
    addTearDown(dark.dispose);
    await dark.ready;
    await dark.configure(dark.revision, 'test passphrase');
    await dark.dispatch(
      revision: dark.revision,
      text: '',
      inputs: [file(doc)],
      deliver: (text, files) async {
        await repo.sendMedia(
          15,
          files,
          text: text,
          darkBinding: dark.deliveryBinding,
        );
      },
    );
    await dark.lock();
    await doc.delete();
    await repo.drainOutbox();
    expect(upload.calls, hasLength(2));
    expect(upload.calls.first.body, isNot([1, 2, 3, 4]));
    expect(upload.calls.last.body, upload.calls.first.body);
    expect(upload.calls.last.name, endsWith('.darkm'));
    expect(upload.calls.last.name, upload.calls.first.name);
    expect(client.sends.single.text, isEmpty);
    expect(client.sends.single.files, hasLength(1));
  });
  test(
    'An explicit processing failure during retry ends automatic delivery',
    () async {
      upload.failures[2] = const UploadError(
        'no',
        issue: UploadIssue.processing,
      );
      await send();
      await repo.drainOutbox();
      await repo.drainOutbox();
      expect(upload.calls, hasLength(2));
      expect(client.sends, isEmpty);
      expect(
        (await db.messages(15)).single.attaches.single.uploadIssue,
        UploadIssue.processing,
      );
      expect(await db.dequeueOutbox(), isEmpty);
    },
  );
}
