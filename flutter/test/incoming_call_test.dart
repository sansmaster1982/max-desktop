import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/ordinary_call.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/windows_incoming_calls.dart';

class _Client extends MaxClient {
  _Client() : super(deviceIdLoader: () async => 'offline-test');
  final socket = _Socket();
  @override
  Future<MaxTransport> openSocket() async => socket;
}

class _Socket implements MaxTransport {
  final _input = StreamController<Uint8List>();
  final ops = <int>[];
  @override
  Stream<Uint8List> get input => _input.stream;
  void send(int op, Map<String, Object?> body, {int cmd = 0, int seq = 51}) {
    _input.add(MaxCodec.frame(seq: seq, opcode: op, payload: body)..[1] = cmd);
  }

  @override
  void add(Uint8List bytes) {
    final header = ByteData.sublistView(bytes);
    final op = header.getUint16(4);
    ops.add(op);
    final reply = switch (op) {
      MaxOp.init => const <String, Object?>{},
      MaxOp.login => const <String, Object?>{
        'profile': {
          'contact': {'id': 42},
        },
        'contacts': [
          {'id': 99, 'flags': 2},
        ],
        'config': {
          'server': {
            'calls-endpoint': 'https://example.test',
            'calls-fast-hangup': true,
          },
        },
      },
      158 => const <String, Object?>{
        'token': 'offline-test-call',
        'token_lifetime_ts': 12,
        'token_refresh_ts': 10,
      },
      167 => const <String, Object?>{'success': true},
      _ => throw StateError('unexpected operation'),
    };
    send(op, reply, cmd: 1, seq: header.getUint16(2));
  }

  @override
  Future<void> flush() async {}
  @override
  void destroy() => unawaited(_input.close());
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 11, title: 'Анна', peerUserId: 8),
    MaxChat(id: 12, title: 'Скрытый', peerUserId: 9, isHidden: true),
  ];
}

Map<String, Object?> _notice({
  String id = 'conversation',
  String type = 'VIDEO',
  String endpoint = 'wss://example.test/signal',
}) {
  final content = utf8.encode(
    jsonEncode({'wse': endpoint, 'wte': 'https://example.test/wt'}),
  );
  final lz4 = [0xf0, content.length - 15, ...content];
  return {
    'callerId': 8,
    'chatId': 11,
    'type': type,
    'conversationId': id,
    'vcp': '${content.length}:${base64Encode(lz4).replaceAll('=', '')}',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Client client;
  Future<void> login([String type = 'WEB']) async {
    client = _Client();
    await client.connect(deviceType: type);
    await client.login('synthetic-local-login');
    addTearDown(client.close);
  }

  test(
    '137 is passive, scoped to one WEB login and ignores duplicates and bots',
    () async {
      await login();
      final offers = <IncomingCallNotice>[];
      final sub = client.incomingCalls.listen(offers.add);
      addTearDown(sub.cancel);
      client.socket.send(137, _notice(id: 'reply'), cmd: 1);
      for (final invalid in [
        {'callerId': 42},
        {'callerId': 99},
        {'callerId': '8'},
        {'type': 'OTHER'},
        {'vcp': ''},
        {'chatId': null},
      ]) {
        client.socket.send(137, {..._notice(id: 'bad'), ...invalid});
      }
      client.socket.send(137, _notice());
      client.socket.send(137, _notice());
      await Future<void>.delayed(Duration.zero);
      expect(offers, hasLength(1));
      expect(offers.single.callerId, 8);
      expect(offers.single.video, isTrue);
      expect(offers.single.toString(), isNot(contains('conversation')));
      expect(client.socket.ops, [MaxOp.init, MaxOp.login]);
      expect(offers.single.isCurrentFor(client), isTrue);
      expect(offers.single.isCurrentFor(_Client()), isFalse);
      await client.login('synthetic-local-login');
      expect(offers.single.isCurrentFor(client), isFalse);
      expect(() => offers.single.claimFor(client), throwsFormatException);
      client.socket.send(137, _notice());
      await Future<void>.delayed(Duration.zero);
      expect(offers, hasLength(2));
      client.socket.send(134, {
        'config': {
          'server': {'p2p-calls-enabled': false},
        },
      });
      client.socket.send(137, _notice(id: 'revoked'));
      await Future<void>.delayed(Duration.zero);
      expect(offers, hasLength(2));
      expect(offers.last.isCurrentFor(client), isFalse);
    },
  );

  test('non-WEB sessions do not offer desktop incoming calls', () async {
    await login('IOS');
    final sub = client.incomingCalls.listen((_) => fail('unexpected offer'));
    addTearDown(sub.cancel);
    client.socket.send(137, _notice());
    await Future<void>.delayed(Duration.zero);
    expect(client.socket.ops, [MaxOp.init, MaxOp.login]);
  });

  Future<IncomingCallNotice> invite(Map<String, Object?> packet) {
    final incoming = client.incomingCalls.first;
    client.socket.send(137, packet);
    return incoming;
  }

  test(
    'unexpected video and unsafe or oversized invitation parameters fail before launch',
    () async {
      await login();
      final invalid = [
        _notice(type: 'AUDIO'),
        _notice(id: 'insecure', endpoint: 'ws://example.test'),
        {..._notice(id: 'large'), 'vcp': '1048577:AAAA'},
        {..._notice(id: 'broken'), 'vcp': '15:AAAA'},
      ];
      for (final row in invalid) {
        final offer = await invite(row);
        final result = await respondToIncomingCall(
          client: client,
          notice: offer,
          action: IncomingCallAction.video,
          title: 'Тест',
        );
        expect(result, anyOf(contains('изменилось'), contains('параметры')));
      }
      expect(client.socket.ops, [MaxOp.init, MaxOp.login]);
    },
  );

  for (final action in IncomingCallAction.values) {
    test(
      'explicit $action uses only the bound incoming conversation',
      () async {
        await login();
        const channel = MethodChannel('maxim/ordinary_call');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final opened = Completer<void>();
        final posts = <Map>[];
        Future<void> native(String method, [Map? event]) =>
            messenger.handlePlatformMessage(
              channel.name,
              channel.codec.encodeMethodCall(
                MethodCall(method, event == null ? null : jsonEncode(event)),
              ),
              (_) {},
            );
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'open') opened.complete();
          if (call.method == 'post') {
            posts.add(jsonDecode(call.arguments as String) as Map);
          }
          if (call.method == 'close') scheduleMicrotask(() => native('closed'));
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final offer = await invite(_notice());
        final outcome = respondToIncomingCall(
          client: client,
          notice: offer,
          action: action,
          title: 'Анна',
        );
        await opened.future;
        await native('message', {'type': 'report', 'name': 'ready'});
        final intent = posts.single['args'][0] as Map;
        expect(intent['mode'], 'incoming');
        expect(intent['accept'], action != IncomingCallAction.decline);
        expect(intent['isVideo'], action == IncomingCallAction.video);
        expect(intent['contactId'], isNull);
        expect(intent['conversationId'], 'conversation');
        expect(intent['vcp'], _notice()['vcp']);
        await native('message', {
          'type': 'rpc',
          'op': 'call_token',
          'id': '1',
          'generation': 1,
          'payload': '{}',
        });
        if (action == IncomingCallAction.decline) {
          await native('message', {
            'type': 'rpc',
            'op': 'fast_hangup',
            'id': '2',
            'generation': 1,
            'payload': jsonEncode({
              'conversationId': 'conversation',
              'reason': 'decline',
            }),
          });
        } else {
          await native('message', {'type': 'report', 'name': 'active'});
        }
        await native('message', {'type': 'report', 'name': 'ended'});
        expect(
          await outcome,
          action == IncomingCallAction.decline
              ? 'Вызов отклонён.'
              : 'Звонок завершён.',
        );
        expect(client.socket.ops, [
          MaxOp.init,
          MaxOp.login,
          158,
          if (action == IncomingCallAction.decline) 167,
        ]);
        expect(() => offer.claimFor(client), throwsFormatException);
      },
    );
  }

  testWidgets(
    'Windows prompts without media, ignores hidden callers and drops stale dialogs',
    (tester) async {
      await login();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(client),
            chatsListProvider.overrideWith(_Chats.new),
          ],
          child: const MaterialApp(
            home: WindowsIncomingCalls(child: Scaffold()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      client.socket.send(137, _notice(type: 'AUDIO'));
      await tester.pumpAndSettle();
      expect(find.text('Ответить голосом'), findsOneWidget);
      expect(find.text('Ответить с видео'), findsNothing);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
      client.socket.send(137, {
        ..._notice(id: 'hidden'),
        'callerId': 9,
        'chatId': 12,
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      client.socket.send(137, _notice(id: 'video'));
      await tester.pumpAndSettle();
      expect(find.text('Ответить с видео'), findsOneWidget);
      expect(find.text('Анна'), findsOneWidget);
      await client.close();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(client.socket.ops, [MaxOp.init, MaxOp.login]);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
