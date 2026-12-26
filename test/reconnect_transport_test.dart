import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/state/ordinary_call.dart';

class _Transport extends Fake implements SecureSocket {
  final input = StreamController<Uint8List>();
  final sent = <Uint8List>[];
  int profile = 7;
  Map<String, Object?> lookup = {};
  bool defer = false;
  bool rejectLogin = false;
  bool rejectInit = false;
  bool closeOnRefusal = false;
  bool loseLoginResponse = false;
  bool closeOnLogin = false;
  Completer<void>? holdFlush;
  bool flushing = false;

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void destroy() => unawaited(input.close());

  @override
  Future<void> flush() async {
    flushing = true;
    try {
      if (holdFlush != null) await holdFlush!.future;
    } finally {
      flushing = false;
    }
  }

  @override
  void add(List<int> bytes) {
    if (flushing) throw StateError('StreamSink is bound to a stream');
    final frame = Uint8List.fromList(bytes);
    sent.add(frame);
    final op = ByteData.sublistView(frame).getUint16(4);
    if (defer || frame[1] != 0 || op == 1) return;
    final payload = <String, Object?>{};
    if ((op == MaxOp.init && rejectInit) ||
        (op == MaxOp.login && rejectLogin)) {
      incoming(
        op,
        {'error': 'refused'},
        cmd: 3,
        seq: ByteData.sublistView(frame).getUint16(2),
      );
      if (closeOnRefusal) {
        holdFlush = Completer<void>();
        unawaited(input.close());
        Timer(const Duration(seconds: 1), () => holdFlush!.complete());
      }
      return;
    }
    if (op == MaxOp.login) {
      if (loseLoginResponse) {
        if (closeOnLogin) unawaited(input.close());
        return;
      }
      payload['profile'] = {
        'contact': {'id': profile, 'phone': '+10000001234'},
      };
      payload['chats'] = [
        {'id': 99},
      ];
      payload['config'] = {
        'server': {
          'p2p-calls-enabled': true,
          'calls-endpoint': 'https://service.invalid/',
          'unrelated': 'ignored',
        },
        'experiments': {'p2p-calls-enabled': true, 'other': 42},
        'user': {'ignored': true},
      };
    }
    if (op == MaxOp.contactByPhone) payload.addAll(lookup);
    incoming(
      op,
      payload,
      seq: ByteData.sublistView(frame).getUint16(2),
      cmd: 1,
    );
  }

  void incoming(
    int op,
    Map<String, Object?> payload, {
    int seq = 543,
    int cmd = 0,
  }) {
    input.add(
      MaxCodec.frame(seq: seq, opcode: op, payload: payload)..[1] = cmd,
    );
  }
}

class _Client extends MaxClient {
  _Client({super.userAgentLoader, super.deviceIdLoader, super.connectionClock});

  final transports = <_Transport>[];
  bool refuse = false;
  bool refuseInit = false;
  bool closeOnRefusal = false;
  bool loseLogin = false;
  bool closeOnLogin = false;
  @override
  Future<MaxTransport> openSocket() async {
    final socket =
        _Transport()
          ..rejectLogin = refuse
          ..rejectInit = refuseInit
          ..closeOnRefusal = closeOnRefusal
          ..closeOnLogin = closeOnLogin
          ..loseLoginResponse = loseLogin;
    transports.add(socket);
    return MaxTransport.tls(socket);
  }
}

void main() {
  late _Client client;
  late _Transport socket;
  setUp(() async {
    client = _Client();
    await client.connect(deviceType: 'WEB');
    await client.login('fixture');
    socket = client.transports.single;
  });
  tearDown(() => client.close());

  test('A slow flush serializes PING, RPC and incoming ACK writes', () async {
    final count = socket.sent.length;
    socket.holdFlush = Completer<void>();
    client.checkConnection();
    final profile = client.currentProfile();
    socket.incoming(128, {
      'chatId': 100,
      'message': {'id': 78, 'text': 'test', 'sender': 11},
    });
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.length, count + 1);
    socket.holdFlush!.complete();
    await profile;
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.skip(count).map((bytes) => bytes[5]), [
      1,
      MaxOp.profile,
      128,
    ]);
    expect(client.currentState, MaxConnectionState.connected);
  });

  test('Queued frames cannot cross a disconnect', () async {
    socket.holdFlush = Completer<void>();
    client.checkConnection();
    final count = socket.sent.length;
    final done = expectLater(
      client.callRpc(client.callSession!, 78, {}),
      throwsA(isA<MaxNotConnected>()),
    );
    await client.close();
    socket.holdFlush!.complete();
    await done;
    expect(socket.sent, hasLength(count));
  });

  test(
    'CONFIG and messages following LOGIN wait for account verification',
    () async {
      await client.close();
      await client.connect(deviceType: 'WEB');
      socket = client.transports.last..defer = true;
      final ids = <int>[];
      final sub = client.incomingStream.listen((msg) => ids.add(msg.chatId));
      addTearDown(sub.cancel);
      final login = client.login('fixture');
      final seq = ByteData.sublistView(socket.sent.last).getUint16(2);
      final combined =
          BytesBuilder()
            ..add(
              MaxCodec.frame(
                seq: seq,
                opcode: MaxOp.login,
                payload: {
                  'profile': {
                    'contact': {'id': 7},
                  },
                },
              )..[1] = 1,
            )
            ..add(
              MaxCodec.frame(
                seq: 32,
                opcode: 134,
                payload: {
                  'config': {
                    'server': {'p2p-calls-enabled': true},
                  },
                },
              ),
            )
            ..add(
              MaxCodec.frame(
                seq: 33,
                opcode: 128,
                payload: {
                  'chatId': 456,
                  'message': {'id': 567, 'text': 'test', 'sender': 11},
                },
              ),
            );
      socket.input.add(combined.toBytes());
      await login;
      await Future<void>.delayed(Duration.zero);
      expect(client.callConfig!['server']['p2p-calls-enabled'], isTrue);
      expect(ids, [456]);
    },
  );

  test('Call requests are scoped to the current WEB login', () async {
    final session = client.callSession!;
    await client.ensureCallConfig(session);
    expect(client.callConfig!['server']['unrelated'], isNull);
    expect(client.callConfig!['user'], isNull);
    final n = socket.sent.length;
    await expectLater(
      client.callRpc(session, 158, {}),
      throwsA(isA<MaxError>()),
    );
    await expectLater(
      client.callRpc(session, 166, {}),
      throwsA(isA<MaxError>()),
    );
    expect(socket.sent.length, n);
    await client.callRpc(session, 158, null);
    expect(socket.sent.last.length, 10);
    expect(socket.sent.last[5], 158);
    await client.callRpc(session, 78, {});
    await client.callRpc(session, 167, {});
    socket.incoming(134, {
      'config': {
        'experiments': {'p2p-calls-enabled': false},
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.callConfig!['experiments']['p2p-calls-enabled'], isFalse);
    await client.reconnect();
    expect(client.callSession, isNot(same(session)));
    await expectLater(
      client.callRpc(session, 78, {}),
      throwsA(isA<MaxNotConnected>()),
    );
    await client.close();
    await client.connect(deviceType: 'UNKNOWN');
    await client.login('fixture');
    expect(client.callSession, isNull);
    expect(client.callConfig, isNull);
  });

  for (final deviceType in ['ANDROID', 'IOS']) {
    test(
      '$deviceType SMS sessions keep their identity for calls, no WEB login',
      () async {
        await client.close();
        await client.connect(deviceType: deviceType);
        expect(client.callSession, isNull);
        await client.login('mobile-fixture');
        final mobile = client.transports.last;
        final session = client.callSession!;
        expect(callReadiness(client), contains('получены'));
        expect(client.transportName, 'TLS');
        expect(client.loginCount, 1);
        await client.ensureCallConfig(session);
        await client.callRpc(session, 158, null);
        await client.callRpc(session, 78, {'isVideo': true});
        await client.callRpc(session, 167, {});
        expect(mobile.sent.map((f) => f[5]), [6, 19, 158, 78, 167]);
        expect(client.transports.length, 2);
        final init = MaxCodec.tryUnpack(mobile.sent.first.sublist(10)) as Map;
        expect(init['userAgent']['deviceType'], deviceType);
        await client.reconnect();
        final reconnected = client.transports.last.sent.first;
        final next = MaxCodec.tryUnpack(reconnected.sublist(10)) as Map;
        expect(next['userAgent']['deviceType'], deviceType);
        expect(client.callSession, isNot(same(session)));
        expect(callReadiness(client), contains('получены'));
        await expectLater(
          client.callRpc(session, 78, {}),
          throwsA(isA<MaxNotConnected>()),
        );
        expect(client.transports.last.sent.map((f) => f[5]), [6, 19]);
      },
    );

    test('$deviceType cannot start a call after config is withdrawn', () async {
      await client.close();
      await client.connect(deviceType: deviceType);
      await client.login('mobile-fixture');
      final link = client.transports.last;
      final session = client.callSession!;
      for (final config in [
        {
          'experiments': {'p2p-calls-enabled': false},
        },
        {
          'server': {
            'p2p-calls-enabled': false,
            'calls-endpoint': 'https://service.invalid/',
          },
        },
        {'server': {}},
      ]) {
        link.incoming(134, {'config': config});
        await Future<void>.delayed(Duration.zero);
        expect(callReadiness(client), contains('не подтвердил'));
        await expectLater(
          client.callRpc(session, 158, null),
          throwsA(isA<MaxError>()),
        );
        await expectLater(
          client.callRpc(session, 78, {}),
          throwsA(isA<MaxError>()),
        );
      }
      expect(link.sent.map((f) => f[5]), [6, 19]);
    });
  }

  test('Only a matching refusal can reject a call ticket', () async {
    socket.defer = true;
    final before = socket.sent.length;
    final result = expectLater(
      client.callRpc(client.callSession!, 158, null),
      throwsA(
        isA<CallTicketRejected>().having(
          (e) => e.toString(),
          'public message',
          isNot(contains('private')),
        ),
      ),
    );
    final seq = ByteData.sublistView(socket.sent.last).getUint16(2);
    socket.incoming(158, {'error': 'private'}, cmd: 3, seq: seq);
    await result;
    expect(socket.sent, hasLength(before + 1));
  });

  test('A malformed success is distinct from a call ticket refusal', () async {
    socket.defer = true;
    final before = socket.sent.length;
    final result = expectLater(
      client.callRpc(client.callSession!, 158, null),
      throwsA(isA<FormatException>()),
    );
    final seq = ByteData.sublistView(socket.sent.last).getUint16(2);
    socket.incoming(78, {}, cmd: 3, seq: seq);
    socket.incoming(158, {}, cmd: 3, seq: (seq + 1) & 0xffff);
    socket.input.add(
      MaxCodec.frame(seq: seq, opcode: 158, payload: null)..[1] = 1,
    );
    await result;
    expect(socket.sent, hasLength(before + 1));
  });

  test('An interrupted call request is never retried', () async {
    socket.defer = true;
    final sent = socket.sent.length;
    final future = expectLater(
      client.callRpc(client.callSession!, 78, {}),
      throwsA(isA<MaxNotConnected>()),
    );
    await client.close();
    await future;
    expect(socket.sent.length, sent + 1);
  });

  test(
    'WEB survives a network switch and clears owner data on logout',
    () async {
      expect(client.maskedPhone, '•••• 1234');
      expect(client.myProfileId, 7);
      expect(client.lastSyncedChats?.length, 1);
      await client.reconnect();
      final init = client.transports.last.sent.first;
      final payload =
          MaxCodec.tryUnpack(Uint8List.sublistView(init, 10)) as Map;
      expect(payload['userAgent']['deviceType'], 'WEB');
      expect(payload['deviceId'], client.deviceId);
      expect(client.currentState, MaxConnectionState.connected);
      var ended = false;
      client.onAuthInvalid = () {
        ended = true;
      };
      client.transports.last.incoming(20, {});
      await Future<void>.delayed(Duration.zero);
      expect(ended, isTrue);
      expect(client.token, isNull);
      expect(client.maskedPhone, isNull);
      expect(client.lastSyncedChats, isNull);
    },
  );

  test(
    'Only message pushes create an incoming message, pings are acknowledged',
    () async {
      final ids = <int>[];
      final sub = client.incomingStream.listen((msg) => ids.add(msg.chatId));
      addTearDown(sub.cancel);
      final data = <String, Object?>{
        'chatId': 123,
        'message': {'id': 567, 'text': 'test', 'sender': 11},
      };
      client.checkConnection();
      expect(socket.sent.last[5], 1);
      socket.incoming(1, {});
      socket.incoming(130, data);
      socket.incoming(128, data, cmd: 1);
      socket.incoming(128, data, cmd: 3);
      socket.incoming(128, data);
      await Future<void>.delayed(Duration.zero);
      expect(ids, [123]);
      final replies = socket.sent.where((f) => f[1] == 1).toList();
      expect(replies.first.length, 10);
      expect(replies.first[5], 1);
      expect(replies.last[5], 128);
      expect(ByteData.sublistView(replies.last).getUint16(2), 543);
      expect(MaxCodec.tryUnpack(Uint8List.sublistView(replies.last, 10)), {
        'chatId': 123,
        'messageId': 567,
      });
    },
  );

  test('Wrong opcode cannot satisfy an outstanding request', () async {
    socket.defer = true;
    final active = client.currentProfile();
    final seq = ByteData.sublistView(socket.sent.last).getUint16(2);
    socket.incoming(MaxOp.chatInfo, {'id': 100}, seq: seq, cmd: 1);
    socket.incoming(MaxOp.profile, {'id': 7}, seq: seq, cmd: 1);
    expect((await active)['id'], 7);
  });

  test('Phone lookup must return exactly one identifiable contact', () async {
    for (final lookup in <Map<String, Object?>>[
      {
        'contacts': [
          {'id': 1},
          {'id': 2},
        ],
      },
      {
        'meta': {'id': 42},
      },
      {
        'contact': {'id': 0},
      },
      {
        'user': {'id': 1},
        'contact': {'id': 2},
      },
    ]) {
      socket.lookup = lookup;
      await expectLater(
        client.findContactByPhone('+10000000000'),
        throwsA(isA<MaxError>()),
      );
    }
    socket.lookup = {
      'contacts': [
        {'id': 23, 'phone': '+10000000000', 'baseUrl': 'https://cdn.max.ru/a'},
      ],
    };
    final result = await client.findContactByPhone('+10000000000');
    expect(result['id'], 23);
    expect(result['avatarUrl'], 'https://cdn.max.ru/a');
  });
  testWidgets(
    'An idle WEB connection survives missed PONGs and backgrounding',
    (tester) async {
      final link = _Client();
      try {
        await link.connect(deviceType: 'WEB');
        await link.login('fixture');
        link.setForeground(false);
        await tester.pump(const Duration(minutes: 2));
        link.setForeground(true);
        await tester.pump(const Duration(seconds: 61));
        expect(link.transports, hasLength(1));
        expect(link.currentState, MaxConnectionState.connected);
        expect(link.reconnectCount, 0);
        expect(link.pingReplies, 0);
        expect(
          link.transports.single.sent.where((frame) => frame[5] == 1).length,
          greaterThan(3),
        );
      } finally {
        await link.close();
      }
    },
  );

  testWidgets('One slow read during idle does not cause another login', (
    tester,
  ) async {
    final link = _Client();
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      final transport = link.transports.single..defer = true;
      await tester.pump(const Duration(seconds: 90));
      final first = transport.sent.lastWhere((f) => f[5] == MaxOp.profile);
      await tester.pump(const Duration(seconds: 16));
      expect(transport.sent.where((f) => f[5] == MaxOp.profile), hasLength(2));
      expect(link.currentState, MaxConnectionState.connected);
      transport.incoming(
        MaxOp.profile,
        {},
        cmd: 1,
        seq: ByteData.sublistView(first).getUint16(2),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 25));
      expect(link.reconnectCount, 0);
      expect(link.transports, hasLength(1));
    } finally {
      await link.close();
    }
  });

  testWidgets('A silent broken connection after resume recovers exactly once', (
    tester,
  ) async {
    final link = _Client();
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      link.setForeground(false);
      link.transports.single.defer = true;
      await tester.pump(const Duration(minutes: 3));
      expect(link.reconnectCount, 0);
      link.setForeground(true);
      await tester.pump(const Duration(seconds: 16));
      expect(link.reconnectCount, 0);
      await tester.pump(const Duration(seconds: 15));
      expect(link.reconnectCount, 1);
      expect(link.lastDisconnectReason, 'Нет ответа от MAX');
      await tester.pump(const Duration(seconds: 35));
      expect(link.currentState, MaxConnectionState.connected);
      expect(link.transports, hasLength(2));
    } finally {
      await link.close();
    }
  });

  testWidgets('Unresponsive device info cannot stall connection forever', (
    tester,
  ) async {
    final link = _Client(
      userAgentLoader: (_) => Completer<Map<String, Object?>>().future,
    );
    try {
      final connecting = link.connect(deviceType: 'ANDROID');
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await connecting;
      await link.login('fixture');
      expect(link.currentState, MaxConnectionState.connected);
    } finally {
      await link.close();
    }
    final blocked = _Client(deviceIdLoader: () => Completer<String>().future);
    try {
      final finished = expectLater(
        blocked.connect(),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      await finished;
      expect(blocked.currentState, MaxConnectionState.disconnected);
    } finally {
      await blocked.close();
    }
  });

  for (final pauseFirst in [true, false]) {
    testWidgets(
      'Pause ${pauseFirst ? "before" : "after"} drop defers retries until resume',
      (tester) async {
        final link = _Client();
        try {
          await link.connect(deviceType: 'WEB');
          await link.login('fixture');
          if (pauseFirst) link.setForeground(false);
          await link.transports.single.input.close();
          await tester.pump();
          if (!pauseFirst) link.setForeground(false);
          link.retryConnection();
          await tester.pump(const Duration(minutes: 2));
          expect(link.transports, hasLength(1));
          expect(link.currentState, MaxConnectionState.reconnecting);
          link.setForeground(true);
          link.setForeground(true);
          await tester.pump(const Duration(seconds: 35));
          await tester.pump();
          expect(link.currentState, MaxConnectionState.connected);
          expect(link.transports, hasLength(2));
          expect(link.reconnectCount, 1);
          expect(link.lastDisconnectReason, 'Соединение закрыто');
        } finally {
          await link.close();
        }
      },
    );
  }

  testWidgets('A refused login waits for the user through network changes', (
    tester,
  ) async {
    final link = _Client();
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      link.refuse = true;
      await link.transports.single.input.close();
      await tester.pump(const Duration(seconds: 36));
      expect(link.currentState, MaxConnectionState.loginPaused);
      expect(link.myProfileId, 7);
      for (var i = 0; i < 10; i++) {
        link.setForeground(false);
        link.networkChanged(available: false);
        link.setForeground(true);
        link.networkChanged(available: true);
        await tester.pump(const Duration(minutes: 2));
      }
      expect(link.transports, hasLength(2));
      expect(link.loginCount, 2);
      link.refuse = false;
      link.retryConnection();
      link.retryConnection();
      expect(link.retryInSeconds, greaterThan(0));
      await tester.pump(const Duration(seconds: 36));
      expect(link.transports, hasLength(3));
      expect(link.currentState, MaxConnectionState.connected);
    } finally {
      await link.close();
    }
  });

  for (final init in [true, false]) {
    testWidgets(
      'Refused ${init ? "INIT" : "LOGIN"} survives an immediate socket close before flush',
      (tester) async {
        final link = _Client(connectionClock: tester.binding.clock.stopwatch());
        try {
          await link.connect(deviceType: 'WEB');
          await link.login('fixture');
          link.refuseInit = init;
          link.refuse = !init;
          link.closeOnRefusal = true;
          await link.transports.single.input.close();
          await tester.pump(const Duration(seconds: 36));
          expect(link.currentState, MaxConnectionState.loginPaused);
          link.networkChanged(available: false);
          link.networkChanged(available: true);
          await tester.pump(const Duration(minutes: 10));
          expect(link.transports, hasLength(2));
          expect(link.loginCount, init ? 1 : 2);
        } finally {
          await link.close();
        }
      },
    );
  }

  testWidgets('A lost login response consumes the reconnect budget', (
    tester,
  ) async {
    final link = _Client(connectionClock: tester.binding.clock.stopwatch());
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      link.loseLogin = true;
      link.closeOnLogin = true;
      await link.transports.single.input.close();
      for (var i = 0; i < 6; i++) {
        await tester.pump(Duration(seconds: link.retryInSeconds));
        expect(link.loginCount, i + 2);
      }
      expect(link.currentState, MaxConnectionState.reconnecting);
      expect(link.retryInSeconds, greaterThan(400));
      expect(link.loginCount, 7);
      final opened = link.transports.length;
      link.retryConnection();
      link.setForeground(false);
      link.setForeground(true);
      await tester.pump(const Duration(minutes: 1));
      expect(link.transports, hasLength(opened));
      expect(link.retryInSeconds, inInclusiveRange(419, 423));
    } finally {
      await link.close();
    }
  });

  testWidgets('Long login timeouts age out of the five-minute window', (
    tester,
  ) async {
    final link = _Client(connectionClock: tester.binding.clock.stopwatch());
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      link.loseLogin = true;
      await link.transports.single.input.close();
      for (var i = 0; i < 6; i++) {
        await tester.pump(Duration(seconds: link.retryInSeconds));
        expect(link.loginCount, i + 2);
        await tester.pump(const Duration(seconds: 30));
      }
      expect(link.retryInSeconds, inInclusiveRange(59, 63));
    } finally {
      await link.close();
    }
  });

  testWidgets('Route changes on a healthy link share one outstanding probe', (
    tester,
  ) async {
    final link = _Client();
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      final t = link.transports.single;
      t.defer = true;
      for (var i = 0; i < 32; i++) {
        link.networkChanged(available: true);
      }
      await tester.pump();
      expect(t.sent.where((f) => f[5] == MaxOp.profile), hasLength(1));
      expect(link.loginCount, 1);
      t.defer = false;
      await tester.pump(const Duration(seconds: 31));
      expect(link.transports, hasLength(1));
      expect(link.reconnectCount, 0);
    } finally {
      await link.close();
    }
  });

  testWidgets(
    'Blocked network defers login and never breaks a healthy connection',
    (tester) async {
      final link = _Client();
      try {
        await link.connect(deviceType: 'WEB');
        await link.login('fixture');
        final t = link.transports.single;
        final frames = t.sent.length;
        link.networkChanged(available: false);
        await tester.pump(const Duration(minutes: 3));
        expect(t.sent, hasLength(frames));
        expect(link.reconnectCount, 0);
        await t.input.close();
        link.retryConnection();
        await tester.pump(const Duration(minutes: 1));
        expect(link.transports, hasLength(1));
        link.networkChanged(available: true);
        link.networkChanged(available: true);
        await tester.pump(const Duration(seconds: 35));
        expect(link.transports, hasLength(2));
        expect(link.currentState, MaxConnectionState.connected);
      } finally {
        await link.close();
      }
    },
  );

  testWidgets('A real drop starts only one retry and resets sequence', (
    tester,
  ) async {
    final link = _Client();
    try {
      await link.connect(deviceType: 'WEB');
      await link.login('fixture');
      await link.transports.single.input.close();
      await tester.pump();
      expect(link.reconnectCount, 1);
      expect(link.retryInSeconds, greaterThan(0));
      link.retryConnection();
      link.retryConnection();
      await tester.pump(const Duration(seconds: 35));
      await tester.pump();
      expect(link.transports, hasLength(2));
      expect(link.currentState, MaxConnectionState.connected);
      expect(link.retryInSeconds, -1);
      expect(link.transports.last.sent.first.sublist(2, 4), [0, 0]);
      expect(link.callSession, isNotNull);
    } finally {
      await link.close();
    }
  });
}
