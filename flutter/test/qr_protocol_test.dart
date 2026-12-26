import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/qr_auth.dart';

const _track = 'synthetic-track';
const _passwordTrack = 'synthetic-password-track';
const _token = 'synthetic-login';
const _challenge = <String, Object?>{
  'trackId': _track,
  'qrLink': 'https://max.ru/synthetic',
  'expiresAt': 1793459600000,
  'pollingInterval': 5000,
  'ttl': 60000,
};
const _approved = <String, Object?>{
  'status': {'loginAvailable': true},
};
const _success = <String, Object?>{
  'token': 'decoy',
  'tokenAttrs': {
    'LOGIN': {'token': _token, 'ttl': 3600},
  },
  'profile': {
    'contact': {'id': 42},
  },
};

// Replace only the socket. Requests and replies use the production codec.
class _Transport implements MaxTransport {
  final _stream = StreamController<Uint8List>();
  final sent = <Uint8List>[];
  Map<String, Object?> reply = {};
  int cmd = 1;
  bool defer = false;
  Uint8List Function(Uint8List)? mutate;

  Iterable<int> get ops =>
      sent.map((f) => ByteData.sublistView(f).getUint16(4));
  Object? payload(int index) => MaxCodec.tryUnpack(sent[index].sublist(10));

  @override
  Stream<Uint8List> get input => _stream.stream;

  @override
  void add(Uint8List data) {
    sent.add(data);
    if (defer) return;
    final frame = MaxCodec.frame(
      seq: ByteData.sublistView(data).getUint16(2),
      opcode: ops.last,
      payload: reply,
    )..[1] = cmd;
    _stream.add(mutate?.call(frame) ?? frame);
  }

  @override
  Future<void> flush() async {}

  @override
  void destroy() => unawaited(_stream.close());
}

class _Client extends MaxClient {
  _Client() : super(deviceIdLoader: () async => 'synthetic-device');
  final opened = <String>[];
  late _Transport socket;

  @override
  Future<MaxTransport> openSocket() async {
    opened.add(transportName);
    return socket = _Transport();
  }
}

void main() {
  late _Client client;
  final rejected = throwsA(isA<MaxLoginFailed>());

  setUp(() => client = _Client());
  tearDown(() => client.close());

  test('WEB numeric extensions preserve QR lifetime and poll interval', () {
    final raw = Uint8List.fromList([
      0x82,
      0xa3,
      ...'ttl'.codeUnits,
      0xc7,
      5,
      1,
      0xce,
      0,
      1,
      0xd4,
      0xba,
      0xaf,
      ...'pollingInterval'.codeUnits,
      0xc7,
      3,
      1,
      0xcd,
      0x13,
      0x88,
    ]);
    final fields = MaxCodec.unpackQr(raw) as Map;
    final code = QrChallenge.fromResponse({..._challenge, ...fields});
    expect(code.ttl.inMilliseconds, 119994);
    expect(code.interval.inSeconds, 5);
    for (final invalid in [
      [0xd4, 2, 1], // wrong extension
      [0xd5, 1, 1, 2], // two scalars
      [0xd4, 1, 0xcd], // truncated
      [0xd4, 1, 0xc3], // bool
    ]) {
      expect(MaxCodec.unpackQr(Uint8List.fromList(invalid)), isNull);
    }
  });

  Future<_Transport> waiting() async {
    await client.connectQr();
    final socket = client.socket..reply = _challenge;
    final code = await client.createQr();
    expect(code.link, _challenge['qrLink']);
    expect(code.trackId, _track);
    expect(code.ttl, const Duration(minutes: 1));
    expect(code.interval, const Duration(seconds: 5));
    expect(code.toString(), isNot(contains(_track)));
    return socket;
  }

  Future<_Transport> approved() async {
    final socket = await waiting();
    socket.reply = _approved;
    expect((await client.pollQr(_track)).available, isTrue);
    return socket;
  }

  test(
    'QR_GET is bodyless, polling and approval never install a token',
    () async {
      final socket = await waiting();
      expect(client.opened, ['WSS']);
      final init = socket.payload(0) as Map;
      expect(init['deviceId'], 'synthetic-device');
      expect(init['userAgent']['deviceType'], 'WEB');
      expect(socket.sent[1], [10, 0, 0, 1, 1, 32, 0, 0, 0, 0]);
      socket.reply = {
        'status': {'ttl': 30000},
      };
      final status = await client.pollQr(_track);
      expect(status.available, isFalse);
      expect(status.ttl, const Duration(seconds: 30));
      await expectLater(client.finishQr(_track), rejected);
      await expectLater(client.pollQr('another-track'), rejected);
      socket.reply = _approved;
      expect((await client.pollQr(_track)).available, isTrue);
      socket.reply = _success;
      final result = await client.finishQr(_track);
      expect(result.token, _token);
      expect(result.profileId, 42);
      expect(result.passwordTrack, isNull);
      expect(result.toString(), isNot(contains(_token)));
      expect(client.token, isNull);
      expect(client.myProfileId, isNull);
      await expectLater(client.finishQr(_track), rejected);
      expect(socket.ops, [6, 288, 289, 289, 291]);
      for (final index in [2, 3, 4]) {
        expect(socket.payload(index), {'trackId': _track});
      }

      await client.close();
      await client.connect(deviceType: 'WEB');
      expect(
        client.opened.last,
        const bool.fromEnvironment('MAXIM_TEST_WSS') ? 'WSS' : 'TLS',
      );
      final session = client.socket..reply = _success;
      expect(session.payload(0), init);
      await client.loginQr(result.token!, result.profileId!);
      expect(client.myProfileId, 42);
      expect(client.token, _token);
      await expectLater(client.connectQr(), rejected);
      await expectLater(client.createQr(), rejected);
      expect(client.currentState, MaxConnectionState.connected);
      expect(session.ops, [6, 19]);
    },
  );

  test(
    'Password takes priority and only its own track can be used once',
    () async {
      final socket = await approved();
      socket.reply = {
        ..._success,
        'passwordChallenge': {'trackId': _passwordTrack, 'hint': 'synthetic'},
      };
      final challenge = await client.finishQr(_track);
      expect(challenge.passwordTrack, _passwordTrack);
      expect(challenge.token, isNull);
      expect(challenge.profileId, isNull);
      await expectLater(client.confirmQrPassword(_track, 'test'), rejected);
      await expectLater(client.confirmQrPassword(_passwordTrack, ''), rejected);
      expect(socket.ops, [6, 288, 289, 291]);
      socket.reply = _success;
      const password = ' test with spaces ';
      final result = await client.confirmQrPassword(_passwordTrack, password);
      expect(result.token, _token);
      expect(result.profileId, 42);
      await expectLater(
        client.confirmQrPassword(_passwordTrack, password),
        rejected,
      );
      expect(socket.ops, [6, 288, 289, 291, 115]);
      expect(socket.payload(4), {
        'trackId': _passwordTrack,
        'password': password,
      });
      expect(client.token, isNull);
    },
  );

  test(
    'Refused password is never retried and server text stays private',
    () async {
      final socket = await approved();
      socket.reply = {
        'tokenAttrs': {},
        'passwordChallenge': {'trackId': _passwordTrack},
      };
      await client.finishQr(_track);
      socket.cmd = 3;
      socket.reply = {'error': 'private', 'message': 'private', ..._success};
      for (var i = 0; i < 2; i++) {
        await expectLater(
          client.confirmQrPassword(_passwordTrack, 'private'),
          throwsA(
            isA<MaxLoginFailed>()
                .having((e) => e.message, 'message', isNot(contains('private')))
                .having(
                  (e) => e.toString(),
                  'error',
                  isNot(contains('private')),
                ),
          ),
        );
      }
      expect(socket.ops, [6, 288, 289, 291, 115]);
      expect(client.token, isNull);
    },
  );

  test('An expired or cancelled challenge cannot be resumed', () async {
    final socket = await waiting();
    socket.reply = {'status': {}};
    final status = await client.pollQr(_track);
    expect(status.available, isFalse);
    expect(status.ttl, Duration.zero);
    await expectLater(client.pollQr(_track), rejected);
    await expectLater(client.finishQr(_track), rejected);
    expect(socket.ops, [6, 288, 289]);
    await client.close();
    final second = await approved();
    second.defer = true;
    final pending = expectLater(
      client.finishQr(_track),
      throwsA(isA<MaxNotConnected>()),
    );
    await expectLater(client.finishQr(_track), rejected);
    await client.close();
    await pending;
    expect(second.ops, [6, 288, 289, 291]);
    await client.connectQr();
    await expectLater(client.finishQr(_track), rejected);
    expect(client.socket.ops, [6]);
  });

  test(
    'QR receiver accepts no regular login, SMS or session requests',
    () async {
      await client.connect(deviceType: 'IOS');
      await expectLater(client.createQr(), rejected);
      await expectLater(client.connectQr(), rejected);
      await expectLater(client.loginQr(_token, 42), rejected);
      expect(client.socket.ops, [6]);
      await client.close();
      await client.connectQr();
      await expectLater(client.login(_token), rejected);
      await expectLater(client.loginQr(_token, 42), rejected);
      await expectLater(
        client.confirm2fa(_track, 'test'),
        throwsA(isA<MaxNotConnected>()),
      );
      await expectLater(
        client.currentProfile(),
        throwsA(isA<MaxNotConnected>()),
      );
      expect(client.socket.ops, [6]);
    },
  );

  test(
    'Mismatched or unconfirmed profile never publishes a session or chats',
    () async {
      final states = <MaxConnectionState>[];
      final subscription = client.connectionState.listen(states.add);
      addTearDown(subscription.cancel);
      for (final profile in [
        {
          'contact': {'id': 43},
        },
        {
          'contact': {'id': '42'},
        },
        {'id': 42},
        null,
      ]) {
        await client.connect(deviceType: 'WEB');
        client.socket.reply = {
          'profile': profile,
          'chats': [
            {'id': 99},
          ],
        };
        await expectLater(
          client.loginQr(_token, 42),
          throwsA(isA<InvalidSession>()),
        );
        expect(client.lastSyncedChats, isNull);
        expect(client.token, isNull);
        expect(client.callSession, isNull);
        expect(client.socket.ops, [6, 19]);
        await client.close();
      }
      expect(states, isNot(contains(MaxConnectionState.connected)));
    },
  );

  test('Mixed error and success markers never authorize a login', () async {
    final socket = await approved();
    socket.reply = {..._success, 'errorCode': 'private'};
    await expectLater(client.finishQr(_track), rejected);
    await expectLater(client.finishQr(_track), rejected);
    expect(socket.ops, [6, 288, 289, 291]);
    expect(client.token, isNull);
  });

  test('WEB coefficient 255 decodes an LZ4 block on the QR receiver', () async {
    await client.connectQr();
    final socket = client.socket..reply = _challenge;
    socket.mutate = (frame) {
      final body = frame.sublist(10);
      // A single literal run is a complete LZ4 block.
      final block = [0xf0, body.length - 15, ...body];
      final result = Uint8List.fromList([...frame.take(10), ...block]);
      ByteData.sublistView(result).setUint32(6, 0xff000000 | block.length);
      return result;
    };
    expect((await client.createQr()).trackId, _track);
    expect(socket.ops, [6, 288]);
  });

  test('A pending LOGIN may not be submitted twice for QR approval', () async {
    await client.connect(deviceType: 'WEB');
    final socket = client.socket..defer = true;
    final pending = expectLater(
      client.loginQr(_token, 42),
      throwsA(isA<MaxNotConnected>()),
    );
    await expectLater(client.loginQr(_token, 42), rejected);
    await client.close();
    await pending;
    expect(socket.ops, [6, 19]);
    expect(client.retryInSeconds, -1);
  });

  test(
    'QR receiver rejects malformed protocol headers without a retry',
    () async {
      await client.connectQr();
      final socket = client.socket..reply = _challenge;
      socket.mutate = (frame) => frame..[0] = MaxProto.protoVersion + 1;
      await expectLater(client.createQr(), throwsA(isA<MaxNotConnected>()));
      expect(socket.ops, [6, 288]);
      expect(client.isConnected, isFalse);
      expect(client.retryInSeconds, -1);
    },
  );

  test('Challenge and status fields are typed and bounded', () {
    for (final (key, value) in <(String, Object?)>[
      ('trackId', ''),
      ('trackId', 'x' * 4097),
      ('qrLink', 1),
      ('qrLink', 'http://max.ru/qr'),
      ('qrLink', 'https://max.ru.example.org/qr'),
      ('qrLink', 'https://someone@max.ru/qr'),
      ('qrLink', 'invalid\nlink'),
      ('expiresAt', double.infinity),
      ('ttl', true),
      ('ttl', 0),
      ('ttl', -1),
      ('pollingInterval', 0),
      ('pollingInterval', double.nan),
      ('pollingInterval', 60001),
    ]) {
      expect(
        () => QrChallenge.fromResponse({..._challenge, key: value}),
        rejected,
      );
    }
    for (final status in [
      null,
      {'ttl': null},
      {'expiresAt': -1},
      {'loginAvailable': 1},
      {'loginAvailable': null},
    ]) {
      expect(() => QrStatus.fromResponse({'status': status}), rejected);
    }
  });

  test(
    'Only a typed LOGIN and profile or an allowed 2FA step are accepted',
    () {
      for (final fields in <Map<String, Object?>>[
        {'tokenAttrs': null},
        {
          'tokenAttrs': {
            'REGISTER': {'token': 'decoy'},
          },
        },
        {
          'tokenAttrs': {
            'LOGIN': {'token': _token, 'ttl': true},
          },
        },
        {
          'tokenAttrs': {
            'LOGIN': {'token': ''},
          },
        },
        {'profile': null},
        {
          'profile': {
            'contact': {'id': 0},
          },
        },
        {
          'profile': {
            'contact': {'id': '42'},
          },
        },
        {'passwordChallenge': null},
        {
          'passwordChallenge': {'trackId': ''},
        },
        {
          'passwordChallenge': {
            'trackId': _passwordTrack,
            'config': {'passMinLen': false},
          },
        },
      ]) {
        expect(
          () => QrResult.fromResponse({
            ..._success,
            ...fields,
          }, allowPassword: true),
          rejected,
        );
      }
      expect(
        () => QrResult.fromResponse({
          ..._success,
          'passwordChallenge': {'trackId': _passwordTrack},
        }, allowPassword: false),
        rejected,
      );
    },
  );
}
