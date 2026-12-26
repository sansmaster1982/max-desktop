import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/own_stories.dart';
import 'package:maxim_messenger/data/max/profile_photo.dart';

class _MemoryClient extends MaxClient implements MaxTransport {
  final _frames = StreamController<Uint8List>();
  final writes = <Object?>[];
  final tickets = <Object?>[];
  final archives = <Object?>[];
  final story = <String, Object?>{
    'id': 42,
    'time': 1700000000000,
    'updateTime': 1700000000001,
    'owner': {'type': 0, 'ownerId': 24},
    'media': {'_type': 'PHOTO'},
    'settings': 0,
    'expiration': 300,
    'viewsCount': 23,
    'reactionsCount': 4,
  };
  void pushServer(Map<String, Object?> server) {
    _frames.add(
      MaxCodec.frame(
        seq: 17,
        opcode: 134,
        payload: {
          'config': {'server': server},
        },
      ),
    );
  }

  int returnedId = 24;
  String url = 'https://upload.oneme.ru/photo';

  @override
  Future<MaxTransport> openSocket() async => this;
  @override
  Stream<Uint8List> get input => _frames.stream;
  @override
  Future<void> flush() async {}
  @override
  void destroy() => unawaited(_frames.close());

  @override
  void add(Uint8List bytes) {
    final header = ByteData.sublistView(bytes);
    final opcode = header.getUint16(4);
    var response = <String, Object?>{};
    if (opcode == MaxOp.login || opcode == MaxOp.profile) {
      response = {
        if (opcode == MaxOp.login)
          'config': {
            'server': {'invite-long': 'MAX\nhttps://max.ru/sample'},
          },
        'profile': {
          'contact': {'id': returnedId},
        },
      };
      if (opcode == MaxOp.profile) {
        writes.add(MaxCodec.tryUnpack(bytes.sublist(10)));
      }
    }
    if (opcode == MaxOp.photoUpload) {
      tickets.add(MaxCodec.tryUnpack(bytes.sublist(10)));
      response = {'url': url};
    }
    if (opcode == MaxOp.storyArchive) {
      archives.add(MaxCodec.tryUnpack(bytes.sublist(10)));
      response = {
        'stories': [story],
        'marker': 1690000000000,
      };
    }
    _frames.add(
      MaxCodec.frame(
        seq: header.getUint16(2),
        opcode: opcode,
        payload: response,
      )..[1] = 1,
    );
  }
}

void main() {
  late _MemoryClient client;
  late Object session;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM'
    '/////w8AH+4F+7C4l8kAAAAASUVORK5CYII=',
  );
  setUp(() async {
    client = _MemoryClient();
    await client.connect(deviceType: 'WEB');
    await client.login('fixture');
    session = client.callSession!;
  });
  tearDown(() async => client.close());

  test(
    'CONFIG invitation is session-bound and invalid text is rejected',
    () async {
      expect(client.invitationText, 'MAX\nhttps://max.ru/sample');
      client.pushServer({'another': true});
      await Future<void>.delayed(Duration.zero);
      expect(client.invitationText, 'MAX\nhttps://max.ru/sample');
      for (final invalid in ['', '   ', '\u0000bad', 'a' * 16385, 123]) {
        client.pushServer({'invite-long': 'valid'});
        await Future<void>.delayed(Duration.zero);
        expect(client.invitationText, 'valid');
        client.pushServer({'invite-long': invalid});
        await Future<void>.delayed(Duration.zero);
        expect(client.invitationText, isNull);
      }
      client.pushServer({'invite-long': 'last'});
      await Future<void>.delayed(Duration.zero);
      expect(client.invitationText, 'last');
      await client.close();
      expect(client.invitationText, isNull);
    },
  );

  test(
    'Archive requests only verified owner metadata using a timestamp cursor',
    () async {
      final page = await client.ownStories(
        owner: 24,
        session: session,
        marker: 1700000000000,
      );
      expect(client.archives.single, {
        'owner': {'type': 0, 'ownerId': 24},
        'count': 15,
        'marker': 1700000000000,
      });
      expect(page.marker, 1690000000000);
      expect(page.stories.single.views, 23);
      expect(page.stories.single.reactions, 4);
      await expectLater(
        client.ownStories(owner: 26, session: session),
        throwsA(isA<MaxNotConnected>()),
      );
      expect(client.archives, hasLength(1));
      expect(client.writes, isEmpty);
      expect(client.tickets, isEmpty);
    },
  );

  test('Malformed and foreign archive rows are discarded as a page', () {
    for (final bad in [
      {
        'owner': {'type': 0, 'ownerId': 32},
      },
      {
        'owner': {'type': 1, 'ownerId': 24},
      },
      {'time': 'invalid'},
      {'viewsCount': true},
      {
        'media': {'_type': 'FILE'},
      },
    ]) {
      expect(
        () => decodeOwnStories({
          'stories': [
            client.story,
            {...client.story, ...bad},
          ],
        }, 24),
        throwsFormatException,
      );
    }
    expect(
      () => decodeOwnStories({'stories': [], 'marker': 'bad'}, 24),
      throwsFormatException,
    );
  });

  test(
    'PROFILE writes only explicit fields, including empty strings',
    () async {
      await client.updateOwnProfile(
        owner: 24,
        session: session,
        lastName: '',
        description: '',
      );
      expect(client.writes.single, {'lastName': '', 'description': ''});
      await client.updateOwnProfile(
        owner: 24,
        session: session,
        firstName: 'Имя',
      );
      expect(client.writes.last, {'firstName': 'Имя'});
      await expectLater(
        client.updateOwnProfile(
          owner: 24,
          session: session,
          description: '😀' * 201,
        ),
        throwsFormatException,
      );
      await expectLater(
        client.updateOwnProfile(owner: 24, session: Object(), firstName: 'Имя'),
        throwsA(isA<MaxNotConnected>()),
      );
      expect(client.writes, hasLength(2));
    },
  );

  test('Wrong owner acknowledgment is rejected with no retry', () async {
    client.returnedId = 52;
    await expectLater(
      client.updateOwnProfile(
        owner: 24,
        session: session,
        description: 'Описание',
      ),
      throwsA(isA<MaxError>()),
    );
    expect(client.writes, hasLength(1));
  });

  Future<void> photo(MockClient transport, {bool Function()? active}) async {
    try {
      await setOwnPhoto(
        client,
        owner: 24,
        session: session,
        png: png,
        active: active ?? () => true,
        httpClient: transport,
      );
    } finally {
      transport.close();
    }
  }

  test(
    'Avatar uses the profile-only ticket and confirmed photo pair',
    () async {
      await photo(
        MockClient((request) async {
          expect(request.followRedirects, isFalse);
          expect(request.url.toString(), client.url);
          expect(
            String.fromCharCodes(request.bodyBytes),
            contains('name="file"; filename="image.png"'),
          );
          return http.Response('{"photos":{"1":{"token":"test-photo"}}}', 200);
        }),
      );
      expect(client.tickets.single, {'count': 1, 'profile': true});
      expect(client.writes.single, {
        'photoToken': 'test-photo',
        'avatarType': 'USER_AVATAR',
      });
    },
  );

  test(
    'Untrusted origin, flat response or interrupted choice cannot change the profile',
    () async {
      await expectLater(
        photo(MockClient((_) async => http.Response('{"token":"wrong"}', 200))),
        throwsFormatException,
      );
      bool current = true;
      await expectLater(
        photo(
          MockClient((_) async {
            current = false;
            return http.Response('{"photos":[{"token":"expired"}]}', 200);
          }),
          active: () => current,
        ),
        throwsA(isA<MaxNotConnected>()),
      );
      client.url = 'https://invalid.example/photo';
      await expectLater(
        photo(MockClient((_) async => fail('untrusted destination'))),
        throwsFormatException,
      );
      expect(client.writes, isEmpty);
    },
  );
}
