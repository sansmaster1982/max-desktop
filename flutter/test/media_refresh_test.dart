import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';

const _voice = MaxAttach(
  type: MaxAttachType.audio,
  fileId: 99,
  downloadUrl: 'https://a.oneme.ru/old',
);

class _Db extends Fake implements AppDatabase {
  MaxChat? row = const MaxChat(id: 12, peerUserId: 12, serverChatId: 78);
  @override
  Future<MaxChat?> chat(int id) async => id == 12 ? row : null;
}

class _Storage extends Fake implements SecureStorage {
  int? owner = 7;
  @override
  Future<int?> readMyUserId() async => owner;
}

class _Client extends Fake implements MaxClient {
  final calls = <(int, int, int, int?, String?)>[];
  @override
  int? myProfileId = 7;
  @override
  int connectionEpoch = 0;
  @override
  MaxConnectionState get currentState => MaxConnectionState.connected;
  @override
  Future<Map<String, dynamic>> requestFileDownload({
    required int fileId,
    required int chatId,
    required int messageId,
  }) async {
    calls.add((88, fileId, chatId, messageId, null));
    return {'url': 'https://a.oneme.ru/new'};
  }

  @override
  Future<Map<String, dynamic>> requestVideoPlay({
    required int videoId,
    int? chatId,
    int? messageId,
    String? token,
  }) async {
    calls.add((83, videoId, chatId!, messageId, token));
    return {'MP4_480': 'https://v.max.ru/new'};
  }
}

void main() {
  late _Client client;
  late _Db db;
  late _Storage storage;
  late MessagesRepository repo;
  setUp(() {
    client = _Client();
    storage = _Storage();
    db = _Db();
    repo = MessagesRepository(client: client, storage: storage, db: db);
  });
  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
  });

  Future<Map<String, dynamic>> info([MaxAttach media = _voice]) =>
      repo.playbackInfo(media, owner: 7, chatId: 12, messageId: 51);

  test(
    'player distinguishes stages without leaking backend or platform details',
    () {
      const secret = 'fixture-private-path-or-url';
      final descriptions =
          PlaybackStage.values
              .map((stage) => stage.describe(Exception(secret)))
              .toSet();
      expect(descriptions, hasLength(PlaybackStage.values.length));
      for (final text in descriptions) {
        expect(text, isNot(contains(secret)));
      }
      final rejected = PlaybackStage.link.describe(
        const MaxRejected(secret, 3, reason: secret),
      );
      expect(rejected, contains('отклонил'));
      expect(rejected, isNot(contains(secret)));
      expect(
        PlaybackStage.link.describe(const MaxNotConnected(secret)),
        contains('Нет связи'),
      );
    },
  );

  test(
    'expired AUDIO URL refreshes once via op 88 with server chat ID',
    () async {
      for (final expired in [401, 403, 404, 410]) {
        client.calls.clear();
        final paths = <String>[];
        final response = await openPlaybackStream(
          _voice,
          httpClient: MockClient((req) async {
            expect(req.followRedirects, isFalse);
            paths.add(req.url.path);
            return req.url.path == '/old'
                ? http.Response('', expired)
                : http.Response('clip', 200);
          }),
          refresh: info,
          current: () => true,
        );
        expect(await response.stream.bytesToString(), 'clip');
        expect(paths, ['/old', '/new']);
        expect(client.calls, [(88, 99, 78, 51, null)]);
      }
    },
  );

  test(
    'VIDEO and VIDEO_MSG without link use op 83 with the confirmed chat',
    () async {
      for (final type in [MaxAttachType.video, MaxAttachType.videoMsg]) {
        client.calls.clear();
        final clip = MaxAttach(type: type, fileId: 98, token: 'video-ticket');
        final response = await openPlaybackStream(
          clip,
          httpClient: MockClient((req) async {
            expect(req.url.host, 'v.max.ru');
            return http.Response('clip', 200);
          }),
          refresh: () => info(clip),
          current: () => true,
        );
        expect(await response.stream.bytesToString(), 'clip');
        expect(client.calls, [(83, 98, 78, 51, 'video-ticket')]);
      }
    },
  );

  test(
    'valid link needs no RPC, a stale replacement cannot cause a loop',
    () async {
      for (final status in [200, 403, 500]) {
        client.calls.clear();
        var attempts = 0;
        final response = openPlaybackStream(
          _voice,
          httpClient: MockClient((_) async {
            attempts++;
            return http.Response('clip', status);
          }),
          refresh: info,
          current: () => true,
        );
        if (status == 200) {
          expect(await (await response).stream.bytesToString(), 'clip');
        } else {
          await expectLater(response, throwsException);
        }
        expect(attempts, status == 403 ? 2 : 1);
        expect(client.calls.length, status == 403 ? 1 : 0);
      }
    },
  );

  test(
    'untrusted, sealed or playlist replacements and redirects never fetched',
    () async {
      for (final url in [
        'https://a.oneme.ru.invalid/x',
        'https://a.max.ru/file.darkm',
        'https://a.oneme.ru/live.m3u8',
        'http://a.oneme.ru/file',
      ]) {
        for (final redirect in [true, false]) {
          var attempts = 0;
          var refreshes = 0;
          await expectLater(
            openPlaybackStream(
              _voice,
              httpClient: MockClient((req) async {
                attempts++;
                return redirect
                    ? http.Response('', 302, headers: {'location': url})
                    : http.Response('', 403);
              }),
              current: () => true,
              refresh: () async {
                refreshes++;
                return {'url': url};
              },
            ),
            throwsException,
          );
          expect(attempts, 1);
          expect(refreshes, redirect ? 0 : 1);
        }
      }
    },
  );

  test(
    'no request after a session change, no speculation about the chat ID',
    () async {
      var current = true;
      var gets = 0;
      await expectLater(
        openPlaybackStream(
          _voice,
          current: () => current,
          httpClient: MockClient((_) async {
            gets++;
            return http.Response('', 403);
          }),
          refresh: () async {
            current = false;
            return {'url': 'https://a.oneme.ru/new'};
          },
        ),
        throwsException,
      );
      expect(gets, 1);
      for (final row in [
        null,
        const MaxChat(id: 12, peerUserId: 12),
        const MaxChat(id: 12, serverChatId: 78, isHidden: true),
        const MaxChat(id: 12, serverChatId: 0, peerUserId: 7),
      ]) {
        db.row = row;
        await expectLater(info(), throwsA(isA<MaxError>()));
      }
      db.row = const MaxChat(id: 12, serverChatId: 78);
      storage.owner = 9;
      await expectLater(info(), throwsA(isA<MaxError>()));
      storage.owner = 7;
      client.myProfileId = 9;
      await expectLater(info(), throwsA(isA<MaxError>()));
      expect(client.calls, isEmpty);
    },
  );
}
