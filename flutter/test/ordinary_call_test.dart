import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/state/ordinary_call.dart';

class _Client implements MaxClient {
  Object? session = Object();
  int reads = 0;
  bool changeSession = false;
  bool rejected = false;
  Exception? ticketError;
  Exception? startError;
  Map<String, dynamic>? startReply;
  final ops = <int>[];
  final wires = <Map<String, Object?>?>[];
  @override
  int? get myProfileId => 11;
  @override
  Object? get callSession {
    reads++;
    return session;
  }

  @override
  Map<String, dynamic>? callConfig = {
    'server': {
      'calls-endpoint': 'https://calls.example.test',
      'calls-fast-hangup': true,
    },
    'unrelated': 'private',
  };
  @override
  Future<void> ensureCallConfig(Object session) async {
    reads++;
  }

  @override
  Future<Map<String, dynamic>> callRpc(
    Object session,
    int opcode,
    Map<String, Object?>? payload,
  ) async {
    if (changeSession) this.session = Object();
    ops.add(opcode);
    wires.add(payload);
    if (opcode == 158 && ticketError != null) throw ticketError!;
    if (opcode == 78 && startError != null) throw startError!;
    return switch (opcode) {
      158 => {
        'token': 'test-sdk-only',
        'token_lifetime_ts': 5,
        'token_refresh_ts': 4,
        'other': 'private',
      },
      78 =>
        startReply ??
            {
              'rejectedParticipants': [
                if (rejected) {'id': '42', 'errorCode': 'UNAVAILABLE'},
              ],
              'internalCallerParams': jsonEncode({
                'endpoint': 'wss://calls.example.test',
              }),
            },
      167 => {'success': true},
      _ => throw StateError('unexpected'),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('maxim/ordinary_call');
  late _Client client;
  late Completer<void> opened;
  late Map openArgs;
  late bool acceptPost;
  late int starts;
  final posts = <Map<String, dynamic>>[];
  Future<void> native(String method, [Object? data]) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, data)),
      (_) {},
    );
  }

  Future<void> event(Map<String, Object?> data) =>
      native('message', jsonEncode(data));
  Future<void> report(String name) => event({'type': 'report', 'name': name});
  Future<void> rpc(
    String id,
    String op, [
    Map<String, Object?> args = const {},
  ]) => event({
    'type': 'rpc',
    'id': id,
    'op': op,
    'generation': 1,
    'payload': jsonEncode(args),
  });
  Future<String> start({
    bool check = false,
    int peer = 42,
    bool video = true,
  }) => runOrdinaryCall(
    client: client,
    check: check,
    video: video,
    title: 'Test',
    peerUserId: peer,
    onStarted: () => starts++,
  );
  setUp(() {
    opened = Completer<void>();
    acceptPost = true;
    starts = 0;
    posts.clear();
    client = _Client();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'open':
          openArgs = call.arguments as Map;
          opened.complete();
          return true;
        case 'post':
          posts.add(
            jsonDecode(call.arguments as String) as Map<String, dynamic>,
          );
          return acceptPost;
        case 'close':
          scheduleMicrotask(() => native('closed'));
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('access checks are isolated and never start a conversation', () async {
    final result = checkCallAccess(client);
    await opened.future;
    expect(openArgs, {
      'check': false,
      'accessCheck': true,
      'video': false,
      'title': 'Проверка доступа к звонкам',
      'apiBaseUrl': 'https://calls.example.test',
    });
    expect(await start(), contains('уже открыто'));
    await report('ready');
    expect(posts.single['method'], 'checkAccess');
    expect((posts.single['args'] as List).length, 1);
    expect(jsonEncode(posts), isNot(contains('contactId')));
    expect(jsonEncode(posts), isNot(contains('private')));
    await rpc('1', 'call_token');
    await report('access_ready');
    expect(await result, contains('подтверждён'));
    expect(client.ops, [158]);
    expect(client.wires, [null]);
    expect(starts, 0);
  });
  test('a missing session or configuration cannot authorize a check', () async {
    client.session = null;
    expect(await checkCallAccess(client), contains('Нет соединения'));
    client.session = Object();
    client.callConfig = null;
    expect(await checkCallAccess(client), contains('настройки'));
    expect(opened.isCompleted, isFalse);
    expect(client.ops, isEmpty);
  });
  test('access success needs a ticket and an unchanged session', () async {
    final result = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await report('access_ready');
    expect(await result, contains('ЗВ-6'));
    expect(client.ops, isEmpty);
    opened = Completer<void>();
    client.changeSession = true;
    final changed = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    expect(await changed, contains('изменилось'));
    expect(client.ops, [158]);
  });
  test('revoked calling configuration prevents stale access success', () async {
    final result = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    client.callConfig = null;
    await report('access_ready');
    expect(await result, contains('настройки'));
  });
  for (final op in ['call_token', 'fast_start', 'fast_hangup']) {
    test('access does not allow a second request ($op)', () async {
      final result = checkCallAccess(client);
      await opened.future;
      await report('ready');
      await rpc('1', 'call_token');
      await rpc('2', op);
      expect(await result, isNot(contains('подтверждён')));
      expect(client.ops, [158]);
      expect(starts, 0);
    });
  }
  test('back during access check cannot issue a late request', () async {
    final result = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await report('cancel');
    await rpc('1', 'call_token');
    expect(await result, contains('отменена'));
    expect(client.ops, isEmpty);
  });
  test('ticket failures disclose only a fixed category', () async {
    client.ticketError = const FormatException('private detail');
    final result = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    final text = await result;
    expect(text, contains('ЗВ-8'));
    expect(text, isNot(contains('private')));
  });

  test('ticket rejection is distinct from SDK rejection', () async {
    client.ticketError = const CallTicketRejected();
    final result = checkCallAccess(client);
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    expect(await result, contains('ЗВ-9'));
    expect(client.ops, [158]);
    expect(posts, hasLength(1));
  });
  for (final pair
      in const {
        'stage_token': 1,
        'stage_auth_timeout': 2,
        'stage_auth_network': 3,
        'stage_auth_denied': 4,
        'stage_auth_server': 5,
        'stage_auth_sdk': 6,
        'stage_auth_limit': 7,
      }.entries) {
    test(
      'access and outgoing use the same safe category for ${pair.key}',
      () async {
        for (final access in [true, false]) {
          opened = Completer<void>();
          final result = access ? checkCallAccess(client) : start();
          await opened.future;
          await report('ready');
          await report(pair.key);
          await report('error');
          expect(await result, contains('ЗВ-${pair.value}'));
          expect(starts, 0);
        }
      },
    );
  }

  test(
    'native post rejection ends the call without awaiting a timeout',
    () async {
      acceptPost = false;
      final result = start();
      await opened.future;
      await report('ready');
      expect(
        await result.timeout(const Duration(seconds: 2)),
        contains('Не удалось'),
      );
      expect(client.ops, isEmpty);
      expect(starts, 0);
      expect(posts.single['method'], 'launch');
    },
  );

  test('asset loading error can arrive before the WebView is ready', () async {
    final result = start(check: true);
    await opened.future;
    await report('stage_assets');
    await report('error');
    expect(await result, 'Не удалось загрузить модуль звонков.');
    expect(posts, isEmpty);
    expect(client.reads, 0);
  });

  test(
    'offline check sends no session data and cannot be opened twice',
    () async {
      client.session = null;
      final result = start(check: true);
      await opened.future;
      expect(await start(), contains('уже открыто'));
      await report('ready');
      await report('ready');
      await event({'type': 'checked', 'ok': true});
      expect(await result, 'Модуль звонков готов.');
      expect(starts, 0);
      expect(posts.single, {'type': 'check'});
      expect(client.reads, 0);
      expect(client.ops, isEmpty);
    },
  );
  test(
    'only the chosen peer, SDK credential and call parameters cross the bridge',
    () async {
      final result = start();
      await opened.future;
      await report('ready');
      await rpc('1', 'call_token');
      expect(starts, 0);
      await rpc('2', 'fast_start', {
        'conversationId': 'abc',
        'internalParams': '{}',
        'isVideo': true,
      });
      expect(starts, 1);
      await report('active');
      await report('cancel');
      await rpc('3', 'fast_hangup', {
        'conversationId': 'abc',
        'reason': 'USER',
      });
      await report('ended');
      expect(await result, 'Звонок завершён.');
      expect(posts.first['method'], 'launch');
      expect(posts.first['args'][0]['contactId'], '42');
      expect(jsonEncode(posts), isNot(contains('private')));
      expect(
        jsonDecode(posts[1]['raw'] as String)['result']['token'],
        'test-sdk-only',
      );
      expect(client.ops, [158, 78, 167]);
      expect(starts, 1);
      expect(client.wires.first, isNull);
      expect(client.wires[1]?['calleeIds'], [42]);
    },
  );
  test('a rejected outgoing request does not enter history', () async {
    client.rejected = true;
    final result = start();
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    await rpc('2', 'fast_start', {
      'conversationId': 'abc',
      'internalParams': '{}',
      'isVideo': true,
    });
    await report('ended');
    expect(await result, contains('ЗВ-10'));
    expect(client.ops, [158, 78]);
    expect(starts, 0);
  });
  Future<void> dialAudio() async {
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    await rpc('2', 'fast_start', {
      'conversationId': 'abc',
      'internalParams': '{}',
      'isVideo': false,
    });
  }

  for (final reply
      in <String, Map<String, dynamic>>{
        'empty params': {'rejectedParticipants': []},
        'missing list': {
          'internalCallerParams': '{"endpoint":"wss://calls.example.test"}',
        },
        'unrelated user': {
          'rejectedParticipants': [
            {'id': 43, 'errorCode': 'private'},
          ],
        },
        'invalid params': {
          'rejectedParticipants': [],
          'internalCallerParams': '[]',
        },
        'insecure endpoint': {
          'rejectedParticipants': [],
          'internalCallerParams': '{"endpoint":"http://private.test"}',
        },
      }.entries) {
    test('cannot start from a malformed response (${reply.key})', () async {
      client.startReply = reply.value;
      final result = start(video: false);
      await dialAudio();
      await report('active');
      await report('ended');
      final outcome = await result;
      expect(outcome, contains('ЗВ-11'));
      expect(outcome, isNot(contains('private')));
      expect(client.ops, [158, 78]);
      expect(starts, 0);
      expect(posts, hasLength(2));
    });
  }

  for (final failure
      in <int, Exception>{
        12: const MaxTimeout('private'),
        13: const MaxError('private'),
      }.entries) {
    test('no automatic redial on start failure ${failure.key}', () async {
      client.startError = failure.value;
      final result = start(video: false);
      await dialAudio();
      final outcome = await result;
      expect(outcome, contains('ЗВ-${failure.key}'));
      expect(outcome, isNot(contains('private')));
      expect(client.ops, [158, 78]);
      expect(starts, 0);
    });
  }

  for (final started in [false, true]) {
    test('SDK error after authorization, started=$started', () async {
      final result = start(video: false);
      if (started) {
        await dialAudio();
      } else {
        await opened.future;
        await report('ready');
        await rpc('1', 'call_token');
      }
      await report('stage_call');
      await report('error');
      expect(await result, contains(started ? 'ЗВ-15' : 'ЗВ-14'));
      expect(starts, started ? 1 : 0);
    });
  }
  test('discard response from a previous connection', () async {
    client.changeSession = true;
    final result = start();
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    expect(await result, contains('изменилось'));
    expect(starts, 0);
    expect(posts.single['method'], 'launch');
  });
  test('rejects injected recipients without calling them', () async {
    final result = start();
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    await rpc('2', 'fast_start', {
      'conversationId': 'abc',
      'internalParams': '{}',
      'isVideo': true,
      'calleeIds': [44],
    });
    expect(await result, contains('Не удалось'));
    expect(client.ops, [158]);
  });
  test(
    'rejects self, invalid peer and insecure call endpoint before opening',
    () async {
      expect(await start(peer: 11), contains('собеседника'));
      expect(await start(peer: 0), contains('собеседника'));
      client.callConfig = {
        'server': {'calls-endpoint': 'http://calls.example.test'},
      };
      expect(await start(), contains('настройки'));
      expect(opened.isCompleted, isFalse);
    },
  );
  test('check rejects live RPC and returns no credentials', () async {
    final result = start(check: true);
    await opened.future;
    await report('ready');
    await rpc('1', 'call_token');
    expect(await result, contains('Не удалось'));
    expect(client.ops, isEmpty);
    expect(client.reads, 0);
    expect(posts.single, {'type': 'check'});
  });
  for (final video in [true, false]) {
    test('permission error matches the call type (video=$video)', () async {
      final result = start(video: video);
      await opened.future;
      await report('ready');
      await report('stage_permissions');
      await report('error');
      final message = await result;
      expect(message, contains('микрофон'));
      expect(message.contains('камер'), video);
      expect(starts, 0);
    });
  }

  test('audio failure never suggests using the camera', () async {
    final result = start(video: false);
    await opened.future;
    await report('ready');
    await report('stage_media');
    await report('error');
    expect(await result, 'Не удалось включить звук.');
  });

  for (final cancel in [true, false]) {
    test(
      'a ringing call without an answer never reports a conversation (cancel=$cancel)',
      () async {
        final result = start(video: false);
        await opened.future;
        await report('ready');
        await rpc('1', 'call_token');
        await rpc('2', 'fast_start', {
          'conversationId': 'abc',
          'internalParams': '{}',
          'isVideo': false,
        });
        expect(starts, 1);
        await report('ringing');
        if (cancel) {
          await report('cancel');
          await report('active');
        }
        await report('ended');
        expect(
          await result,
          cancel
              ? 'Вызов отменён до соединения.'
              : 'Соединение не установлено.',
        );
      },
    );
  }

  test('back releases the call slot', () async {
    final result = start();
    await opened.future;
    await native('closed');
    expect(await result, 'Соединение не установлено.');
    expect(starts, 0);
    expect(await start(peer: 0), contains('собеседника'));
  });
  test(
    'Readiness checks only local config without call credentials or RPC',
    () {
      expect(callReadiness(client), contains('получены'));
      client.callConfig = {
        'server': {
          'calls-endpoint': 'https://calls.example.test',
          'p2p-calls-enabled': false,
        },
      };
      expect(callReadiness(client), contains('не подтвердил'));
      client.session = null;
      expect(callReadiness(client), contains('Нет соединения'));
      expect(client.ops, isEmpty);
      expect(posts, isEmpty);
    },
  );
}
