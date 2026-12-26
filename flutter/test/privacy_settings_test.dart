import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/privacy_settings.dart';

const _permissions = <String, Object>{
  'SEARCH_BY_PHONE': 'ALL',
  'CHATS_INVITE': 'ALL',
  'INCOMING_CALL': 'ALL',
  'CONTENT_LEVEL_ACCESS': false,
};
const _user = <String, Object>{
  ..._permissions,
  'FAMILY_PROTECTION': 'OFF',
  'SAFE_MODE': false,
  'PHONE_NUMBER_PRIVACY': 'ALL',
  'HIDDEN': false,
};

/// Replace the socket only. Exercise the real login, request matching,
/// unsolicited responses, write queue and disconnection code.
class _Transport implements MaxTransport {
  final _input = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get input => _input.stream;

  Map<String, Object?>? loginConfig;
  int owner = 40;
  Map<String, Object?>? afterLogin;
  int? pendingSeq;
  final writes = <Object?>[];
  Completer<void>? hold;
  @override
  Future<void> flush() async => await hold?.future;

  @override
  void destroy() => unawaited(_input.close());

  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final op = header.getUint16(4);
    final seq = header.getUint16(2);
    if (op == 22) {
      pendingSeq = seq;
      writes.add(MaxCodec.tryUnpack(data.sublist(10)));
      return;
    }
    final payload = <String, Object?>{};
    if (op == MaxOp.login) {
      payload['profile'] = {
        'contact': {'id': owner},
      };
      if (loginConfig != null) payload['config'] = loginConfig;
    }
    final response = MaxCodec.frame(seq: seq, opcode: op, payload: payload)
      ..[1] = 1;
    if (op == MaxOp.login && afterLogin != null) {
      _input.add(Uint8List.fromList([...response, ..._push(afterLogin!)]));
    } else {
      _input.add(response);
    }
  }

  Uint8List _push(Map<String, Object?> user) => MaxCodec.frame(
    seq: 420,
    opcode: 134,
    payload: {
      'config': {'user': user},
    },
  );

  Future<void> push(Map<String, Object?> user) async {
    _input.add(_push(user));
    await Future<void>.delayed(Duration.zero);
  }

  void reply(Map<String, Object?>? data, {int cmd = 1}) {
    _input.add(
      MaxCodec.frame(seq: pendingSeq!, opcode: 22, payload: data)..[1] = cmd,
    );
    pendingSeq = null;
  }

  void confirm(Map<String, Object> user) =>
      reply({'hash': 'sample', 'user': user});
}

class _Client extends MaxClient {
  _Client() : super(deviceIdLoader: () async => 'test-device');
  late _Transport transport;
  @override
  Future<MaxTransport> openSocket() async => transport = _Transport();
}

void main() {
  late _Client client;
  late _Transport socket;

  setUp(() async {
    client = _Client();
    await client.connect(deviceType: 'WEB');
    socket = client.transport;
  });
  tearDown(() => client.close());

  Future<void> login([Map<String, Object> user = _user]) async {
    socket.loginConfig = {'user': user, 'hash': 'not stored'};
    await client.login('fixture');
  }

  test(
    'LOGIN filters config and combines a following CONFIG after verification',
    () async {
      final events = <Map<String, Object>>[];
      final subscription = client.privacyChanges.listen(events.add);
      addTearDown(subscription.cancel);
      await socket.push({'HIDDEN': true});
      expect(client.privacySettings, isEmpty);
      socket.afterLogin = {'SAFE_MODE': true};
      await login({..._user, 'UNRELATED': 'ignored'});
      await Future<void>.delayed(Duration.zero);
      expect(client.privacySettings, {..._user, 'SAFE_MODE': true});
      expect(events.last, client.privacySettings);
      expect(() => client.privacySettings.clear(), throwsUnsupportedError);
      await socket.push({'INCOMING_CALL': 'NOBODY', 'other': 42});
      expect(events.last, {
        ..._user,
        'SAFE_MODE': true,
        'INCOMING_CALL': 'NOBODY',
      });
      await client.close();
      await Future<void>.delayed(Duration.zero);
      expect(events.last, isEmpty);
      expect(client.privacySettings, isEmpty);
    },
  );

  test(
    'Unknown, missing and managed protections disallow guarded changes',
    () async {
      await login(_permissions);
      const contacts = 'CONTACTS';
      for (final delta in <Map<String, Object>>[
        {},
        {'SAFE_MODE': false},
        {'FAMILY_PROTECTION': 'MANAGEABLE'},
        {'FAMILY_PROTECTION': 'ADMIN', 'SAFE_MODE': true},
      ]) {
        await socket.push(delta);
        for (final key in _permissions.keys) {
          final value = key == 'CONTENT_LEVEL_ACCESS' ? true : contacts;
          expect(await client.updatePrivacySetting(key, value), isFalse);
        }
        expect(await client.restrictPrivacyToContacts(), isFalse);
      }
      expect(socket.writes, isEmpty);
      await socket.push({'SAFE_MODE': false});
      expect(
        canUpdatePrivacySetting(client.privacySettings, 'INCOMING_CALL'),
        isTrue,
      );
      await socket.push({'SAFE_MODE': 0});
      expect(client.privacySettings, isEmpty);
      expect(await client.restrictPrivacyToContacts(), isFalse);
    },
  );

  test(
    'Rejects unknown, read-only and invalid choices without a request',
    () async {
      expect(await client.updatePrivacySetting('HIDDEN', true), isFalse);
      await login();
      for (final e
          in <String, Object>{
            'UNKNOWN': false,
            'SAFE_MODE': true,
            'FAMILY_PROTECTION': 'ADMIN',
            'INCOMING_CALL': 'NOBODY',
            'SEARCH_BY_PHONE': 'NOBODY',
            'CHATS_INVITE': false,
            'HIDDEN': 1,
            'CONTENT_LEVEL_ACCESS': 'true',
            'PHONE_NUMBER_PRIVACY': 'EVERYONE',
          }.entries) {
        expect(await client.updatePrivacySetting(e.key, e.value), isFalse);
      }
      expect(await client.updatePrivacySetting('HIDDEN', false), isFalse);
      expect(socket.writes, isEmpty);
    },
  );

  test(
    'Each of the six options sends one narrow USER_SETTINGS request',
    () async {
      await login();
      for (final e
          in <String, Object>{
            'SEARCH_BY_PHONE': 'CONTACTS',
            'INCOMING_CALL': 'CONTACTS',
            'CHATS_INVITE': 'CONTACTS',
            'CONTENT_LEVEL_ACCESS': true,
            'PHONE_NUMBER_PRIVACY': 'NOBODY',
            'HIDDEN': true,
          }.entries) {
        final patch = {e.key: e.value};
        final sent = client.updatePrivacySetting(e.key, e.value);
        expect(socket.writes.last, {
          'settings': {'user': patch},
        });
        expect(client.privacySettings[e.key], _user[e.key]);
        socket.confirm(patch);
        expect(await sent, isTrue);
        expect(client.privacySettings[e.key], e.value);
      }
      expect(socket.writes, hasLength(6));
    },
  );

  test(
    'A restricted profile can still hide its number and online status',
    () async {
      await login({
        ..._user,
        'SAFE_MODE': true,
        'FAMILY_PROTECTION': 'MANAGEABLE',
      });
      final sent = client.updatePrivacySetting('HIDDEN', true);
      socket.confirm({'HIDDEN': true});
      expect(await sent, isTrue);
      final second = client.updatePrivacySetting(
        'PHONE_NUMBER_PRIVACY',
        'NOBODY',
      );
      socket.confirm({'PHONE_NUMBER_PRIVACY': 'NOBODY'});
      expect(await second, isTrue);
    },
  );

  test(
    'Missing, malformed and negative replies never confirm or repeat',
    () async {
      await login();
      final cases = <Map<String, Object?>?>[
        null,
        for (final key in ['success', 'ok'])
          {
            'hash': 'x',
            key: false,
            'user': {'HIDDEN': true},
          },
        {'hash': 'x'},
        {
          'user': {'HIDDEN': true},
        },
        {
          'hash': 42,
          'user': {'HIDDEN': true},
        },
        {
          'hash': 'x',
          'user': {'HIDDEN': 1},
        },
        {
          'hash': 'x',
          'user': {'HIDDEN': false},
        },
        {
          'hash': 'x',
          'user': {'HIDDEN': true, 'SAFE_MODE': 'no'},
        },
        {
          'hash': 'x',
          'error': 'denied',
          'user': {'HIDDEN': true},
        },
        {
          'hash': 'x',
          'errorCode': 403,
          'user': {'HIDDEN': true},
        },
        {
          'hash': 'x',
          'config': {
            'user': {'HIDDEN': true},
          },
        },
      ];
      for (final body in cases) {
        await socket.push({'HIDDEN': false});
        final sent = client.updatePrivacySetting('HIDDEN', true);
        socket.reply(body);
        expect(await sent, isFalse);
        expect(client.privacySettings['HIDDEN'], isNot(true));
      }
      await socket.push({'HIDDEN': false});
      final rejected = client.updatePrivacySetting('HIDDEN', true);
      socket.reply({
        'hash': 'x',
        'user': {'HIDDEN': true},
      }, cmd: 3);
      expect(await rejected, isFalse);
      expect(socket.writes, hasLength(cases.length + 1));
      expect(client.privacySettings, _user);
    },
  );

  test(
    'Unconfirmed broadening stays unknown until the server refreshes it',
    () async {
      await login({..._user, 'INCOMING_CALL': 'CONTACTS'});
      final sent = client.updatePrivacySetting('INCOMING_CALL', 'ALL');
      socket.reply({'hash': 'x'});
      expect(await sent, isFalse);
      expect(client.privacySettings.containsKey('INCOMING_CALL'), isFalse);
      expect(await client.restrictPrivacyToContacts(), isFalse);
      expect(
        await client.updatePrivacySetting('INCOMING_CALL', 'ALL'),
        isFalse,
      );
      await socket.push({'INCOMING_CALL': 'ALL'});
      expect(client.privacySettings['INCOMING_CALL'], 'ALL');
      expect(socket.writes, hasLength(1));
    },
  );

  test(
    'Do not offer weaker options for an irreversible NOBODY setting',
    () async {
      await login({
        ..._user,
        'INCOMING_CALL': 'NOBODY',
        'CHATS_INVITE': 'NOBODY',
      });
      for (final key in ['INCOMING_CALL', 'CHATS_INVITE']) {
        expect(await client.updatePrivacySetting(key, 'ALL'), isFalse);
        expect(await client.updatePrivacySetting(key, 'CONTACTS'), isFalse);
      }
      expect(socket.writes, isEmpty);
    },
  );

  test(
    'Restrict applies a single partial patch and never broadens NOBODY',
    () async {
      await login({
        ..._user,
        'INCOMING_CALL': 'NOBODY',
        'SEARCH_BY_PHONE': 'CONTACTS',
      });
      const patch = {'CHATS_INVITE': 'CONTACTS', 'CONTENT_LEVEL_ACCESS': true};
      final sent = client.restrictPrivacyToContacts();
      expect(socket.writes.single, {
        'settings': {'user': patch},
      });
      socket.confirm(patch);
      expect(await sent, isTrue);
      expect(client.privacySettings['INCOMING_CALL'], 'NOBODY');
      expect(await client.restrictPrivacyToContacts(), isTrue);
      expect(socket.writes, hasLength(1));
    },
  );

  test(
    'Restrict requires four confirmed settings and a complete response',
    () async {
      await login({..._user}..remove('CHATS_INVITE'));
      expect(await client.restrictPrivacyToContacts(), isFalse);
      expect(socket.writes, isEmpty);
      await socket.push({'CHATS_INVITE': 'ALL'});
      final sent = client.restrictPrivacyToContacts();
      expect(socket.writes.single, {
        'settings': {
          'user': {
            'INCOMING_CALL': 'CONTACTS',
            'SEARCH_BY_PHONE': 'CONTACTS',
            'CHATS_INVITE': 'CONTACTS',
            'CONTENT_LEVEL_ACCESS': true,
          },
        },
      });
      socket.confirm({'INCOMING_CALL': 'CONTACTS'});
      expect(await sent, isFalse);
      expect(client.privacySettings['INCOMING_CALL'], 'CONTACTS');
      expect(client.privacySettings.containsKey('SEARCH_BY_PHONE'), isFalse);
    },
  );

  test('A racing push takes priority over an older write response', () async {
    await login();
    final sent = client.updatePrivacySetting('INCOMING_CALL', 'CONTACTS');
    expect(await client.updatePrivacySetting('HIDDEN', true), isFalse);
    await socket.push({'INCOMING_CALL': 'NOBODY', 'HIDDEN': true});
    socket.confirm({'INCOMING_CALL': 'CONTACTS', 'HIDDEN': false});
    expect(await sent, isFalse);
    expect(client.privacySettings['INCOMING_CALL'], 'NOBODY');
    expect(client.privacySettings['HIDDEN'], isTrue);
    expect(socket.writes, hasLength(1));
  });

  test(
    'Do not send if a guard becomes active while waiting for the socket',
    () async {
      await login();
      final blocker = socket.hold = Completer<void>();
      final profile = client.currentProfile();
      final sent = client.restrictPrivacyToContacts();
      await socket.push({'SAFE_MODE': true});
      blocker.complete();
      await profile;
      expect(await sent, isFalse);
      expect(socket.writes, isEmpty);
    },
  );

  test(
    'Disconnect cancels pending updates and cannot leak to another owner',
    () async {
      await login();
      final sent = client.updatePrivacySetting('HIDDEN', true);
      await client.close();
      expect(await sent, isFalse);
      expect(client.privacySettings, isEmpty);
      await client.connect(deviceType: 'ANDROID');
      socket = client.transport..owner = 41;
      await login({'PHONE_NUMBER_PRIVACY': 'NOBODY'});
      expect(client.privacySettings, {'PHONE_NUMBER_PRIVACY': 'NOBODY'});
      expect(socket.writes, isEmpty);
    },
  );

  test(
    'Reconnecting does not reuse the previous permissions or replay a write',
    () async {
      await login();
      final sent = client.updatePrivacySetting('HIDDEN', true);
      await client.reconnect();
      expect(await sent, isFalse);
      expect(client.myProfileId, 40);
      expect(client.privacySettings, isEmpty);
      expect(await client.restrictPrivacyToContacts(), isFalse);
      expect(client.transport.writes, isEmpty);
      await client.transport.push({'HIDDEN': true});
      expect(client.privacySettings, {'HIDDEN': true});
    },
  );

  test(
    'Same owner and socket after re-login cannot inherit an old write',
    () async {
      await login();
      final sent = client.updatePrivacySetting('HIDDEN', true);
      await login({'HIDDEN': false});
      socket.confirm({'HIDDEN': true});
      expect(await sent, isFalse);
      expect(client.privacySettings, {'HIDDEN': false});
      expect(socket.writes, hasLength(1));
    },
  );
}
