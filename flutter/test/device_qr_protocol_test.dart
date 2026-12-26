import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';

const _id = '11111111-2222-4333-8444-555555555555';
const _link = 'https://max.ru/:auth/$_id';
const _another = 'https://max.ru/:auth/aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
const _token = 'synthetic-local-login';
const _owner = 42;

DeviceQrCode _scan() => DeviceQrCode.tryParse(_link)!;

// All connection paths, including reconnects, terminate in a memory stream.
// There is no second client, real device ID or network transport in this test.
final class _OfflineClient extends MaxClient {
  _OfflineClient() : super(deviceIdLoader: () async => 'synthetic-device');

  final sockets = <_MemorySocket>[];

  @override
  Future<MaxTransport> openSocket() async {
    final socket = _MemorySocket();
    sockets.add(socket);
    return socket;
  }
}

final class _MemorySocket implements MaxTransport {
  final _input = StreamController<Uint8List>();
  final ops = <int>[];
  final approvals = <Object?>[];
  int command = 1;
  Map<String, Object?>? reply = const {};
  Completer<void>? blockFlush;
  bool dropReply = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final op = header.getUint16(4);
    ops.add(op);
    Map<String, Object?>? payload = const {};
    switch (op) {
      case MaxOp.init:
      case MaxOp.sessionsInfo:
        break;
      case MaxOp.login:
        payload = const {
          'profile': {
            'contact': {'id': _owner},
          },
        };
      case MaxOp.qrApprove:
        approvals.add(MaxCodec.unpackQr(data.sublist(10)));
        if (dropReply) return;
        payload = reply;
      default:
        fail('Unexpected operation on the in-memory connection: $op');
    }
    _input.add(
      MaxCodec.frame(seq: header.getUint16(2), opcode: op, payload: payload)
        ..[1] = op == MaxOp.qrApprove ? command : 1,
    );
  }

  @override
  Future<void> flush() => blockFlush?.future ?? Future<void>.value();

  @override
  void destroy() => unawaited(_input.close());
}

void main() {
  late _OfflineClient client;
  final rejected = throwsA(
    isA<DeviceQrError>().having(
      (e) => e.toString(),
      'displayed error',
      isNot(contains(_id)),
    ),
  );

  setUp(() => client = _OfflineClient());
  tearDown(() => client.close());

  Future<_MemorySocket> signIn([String platform = 'ANDROID']) async {
    await client.connect(deviceType: platform);
    await client.login(_token);
    final socket = client.sockets.last;
    expect(socket.ops, [MaxOp.init, MaxOp.login]);
    expect(client.myProfileId, _owner);
    expect(MaxClient.callSessionLabel(client.callSession), platform);
    return socket;
  }

  Future<void> approve(
    DeviceQrCode code, {
    Object? login,
    int? owner,
    bool Function()? canSend,
  }) => client.approveDeviceQr(
    code,
    login: login ?? client.callSession!,
    owner: owner ?? client.myProfileId!,
    canSend: canSend ?? () => true,
  );

  test('Only canonical login links are recognized, entirely offline', () {
    final code = _scan();
    expect(code.fingerprint, 'EBBB 4419');
    expect(code.fingerprint, isNot(contains(_id)));
    expect(code.toString(), isNot(contains(_id)));
    expect(code.fingerprint, _scan().fingerprint);
    expect(
      DeviceQrCode.tryParse(_another)!.fingerprint,
      isNot(code.fingerprint),
    );
    for (final raw in <String?>[
      null,
      '',
      _id,
      'http://max.ru/:auth/$_id',
      'https://MAX.ru/:auth/$_id',
      'https://max.ru:443/:auth/$_id',
      'https://max.ru.example.org/:auth/$_id',
      'https://someone@max.ru/:auth/$_id',
      'https://max.ru@other.invalid/:auth/$_id',
      'https://max.ru/%3Aauth/$_id',
      'https://max.ru/a/../:auth/$_id',
      "https://max.ru/:auth/${_id.replaceAll('-', '')}",
      _another.replaceFirst('aaaaaaaa', 'AAAAaaaa'),
      '$_link/',
      '$_link?',
      '$_link?redirect=example',
      '$_link#',
      '$_link#fragment',
      ' $_link',
      '$_link\n',
      '$_link\u0000',
      '$_link$_link',
    ]) {
      expect(DeviceQrCode.tryParse(raw), isNull);
    }
    expect(client.sockets, isEmpty);
  });

  for (final platform in ['ANDROID', 'IOS']) {
    test(
      '$platform sends only the link once and preserves the session',
      () async {
        final socket = await signIn(platform);
        expect(client.canApproveDeviceQr, isTrue);
        final login = client.callSession!;
        socket.reply = platform == 'ANDROID' ? const {} : null;
        final code = _scan();
        expect(socket.approvals, isEmpty);
        await approve(code);
        await expectLater(approve(code), rejected);
        expect(client.sockets, [socket]);
        expect(socket.ops, [6, 19, 290]);
        expect(socket.approvals, [
          {'qrLink': _link},
        ]);
        expect(client.callSession, same(login));
        expect(client.token, _token);
        expect(client.myProfileId, _owner);
      },
    );
  }

  test('WEB may not approve another login', () async {
    final socket = await signIn('WEB');
    expect(client.canApproveDeviceQr, isFalse);
    await expectLater(approve(_scan()), rejected);
    expect(socket.ops, [6, 19]);
    expect(client.sockets, [socket]);
  });

  test(
    'Approval requires an active session, matching owner and consent',
    () async {
      expect(client.canApproveDeviceQr, isFalse);
      await expectLater(
        approve(_scan(), login: Object(), owner: _owner),
        rejected,
      );
      expect(client.sockets, isEmpty);
      final socket = await signIn();
      await expectLater(approve(_scan(), owner: _owner + 1), rejected);
      await expectLater(approve(_scan(), login: Object()), rejected);
      await expectLater(approve(_scan(), canSend: () => false), rejected);
      expect(socket.ops, [6, 19]);
    },
  );

  test(
    'Consent must still hold when a queued request reaches the socket',
    () async {
      final socket = await signIn();
      final gate = socket.blockFlush = Completer<void>();
      final previous = client.sessionsInfo();
      expect(socket.ops, [6, 19, 96]);
      var consent = true;
      final pending = expectLater(
        approve(_scan(), canSend: () => consent),
        rejected,
      );
      consent = false;
      gate.complete();
      await previous;
      await pending;
      expect(socket.ops, [6, 19, 96]);
    },
  );

  test('A new login under the same profile cannot reuse old consent', () async {
    final first = await signIn();
    final login = client.callSession!;
    await client.close();
    final second = await signIn();
    expect(client.callSession, isNot(same(login)));
    await expectLater(approve(_scan(), login: login), rejected);
    expect(first.ops, [6, 19]);
    expect(second.ops, [6, 19]);
  });

  test(
    'A refusal or error never counts as approval or triggers a retry',
    () async {
      final socket = await signIn();
      for (final (command, reply) in <(int, Map<String, Object?>)>[
        (3, {}),
        (1, {'error': _link}),
        (1, {'errorCode': _link}),
        (1, {'success': false}),
        (1, {'approved': true, 'valid': false}),
        (1, {'ok': true, 'error': _link}),
        (1, {'success': 'true'}),
        (1, {'unexpected': true}),
      ]) {
        socket.command = command;
        socket.reply = reply;
        final before = socket.approvals.length;
        final code = _scan();
        await expectLater(approve(code), rejected);
        await expectLater(approve(code), rejected);
        expect(socket.approvals, hasLength(before + 1));
      }
      expect(client.sockets, [socket]);
    },
  );

  test('Double tap and a lost reply cannot duplicate approval', () async {
    final socket = await signIn();
    socket.dropReply = true;
    final code = _scan();
    final first = expectLater(approve(code), rejected);
    await expectLater(approve(code), rejected);
    await expectLater(approve(DeviceQrCode.tryParse(_another)!), rejected);
    expect(socket.ops, [6, 19, 290]);
    await client.close();
    await first;
    expect(client.sockets, [socket]);
    expect(socket.approvals, hasLength(1));
  });
}
