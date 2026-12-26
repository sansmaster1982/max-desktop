import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';

const _address = 'owner@example.invalid';
const _password = 'OnlyATest7!';
const _code = '000732';
const _challengeId = 'private-email-challenge';
const _echo = '$_address $_password $_code $_challengeId';

class _EmailServer {
  Object login = Object();
  int owner = 42;
  int? deny;
  int? timeout;
  int? newOwnerAfter;
  int? reconnectAfter;
  final ops = <int>[];
  final payloads = <int, Map<String, Object?>>{};
  final replies = <int, Object?>{
    104: {
      'password': {'enabled': true},
    },
    112: {'trackId': 'create'},
    113: {'trackId': 'password-verified'},
    109: {'trackId': _challengeId, 'blockingDuration': 600, 'codeLength': 6},
    110: {'trackId': 'done', 'email': _address},
  };

  late final flow = AccountPasswordFlow(
    session: () => login,
    owner: () => owner,
    request: (session, op, payload) async {
      expect(session, same(login));
      ops.add(op);
      payloads[op] = payload;
      if (op == timeout) throw Exception(_echo);
      if (op == reconnectAfter) login = Object();
      if (op == newOwnerAfter) owner = 43;
      return MaxFrame(
        cmd: op == deny ? 3 : 1,
        seq: ops.length,
        opcode: op,
        body: Uint8List(0),
        decoded: op == deny ? {'error': _echo} : replies[op],
      );
    },
  );

  Future<RecoveryEmailChallenge> send({
    String current = _password,
    String email = _address,
    AccountPasswordStatus expected = AccountPasswordStatus.enabled,
  }) => flow.requestEmailCode(
    login: login,
    expected: expected,
    current: current,
    email: email,
  );

  Future<bool> confirm(
    RecoveryEmailChallenge challenge, [
    String code = _code,
  ]) => flow.confirmEmail(challenge: challenge, code: code);
}

void main() {
  final rejected = throwsA(
    isA<AccountPasswordError>().having(
      (e) => [e.toString(), e.message, e.status].join(' '),
      'sanitized error',
      allOf(
        isNot(contains(_address)),
        isNot(contains(_password)),
        isNot(contains(_code)),
        isNot(contains(_challengeId)),
      ),
    ),
  );

  test(
    'Only resend is delayed, and leading zeros survive verification',
    () async {
      final s = _EmailServer();
      final pending = s.send(email: '  $_address  ');
      await expectLater(s.send(), rejected);
      final challenge = await pending;
      expect(s.ops, [104, 112, 113, 109]);
      expect(s.payloads[104], isEmpty);
      expect(s.payloads[112], {'type': 0});
      expect(s.payloads[113], {'trackId': 'create', 'password': _password});
      expect(s.payloads[109], {
        'trackId': 'password-verified',
        'email': _address,
      });
      await expectLater(
        s.send(),
        throwsA(
          isA<AccountPasswordError>().having(
            (e) => e.message,
            'server resend delay',
            matches(RegExp(r'\b(?:5[0-9]{2}|600)\b')),
          ),
        ),
      );
      s.replies[104] = {
        'password': {'enabled': true, 'email': _address.toUpperCase()},
      };
      final confirmation = s.confirm(challenge);
      await expectLater(s.confirm(challenge), rejected);
      expect(await confirmation, isTrue);
      expect(s.payloads[110], {'trackId': _challengeId, 'verifyCode': _code});
      await expectLater(s.confirm(challenge), rejected);
      expect(s.ops, [104, 112, 113, 109, 110, 104]);
    },
  );

  test(
    'A code-length reply without a new track keeps the verified track',
    () async {
      final s = _EmailServer()..replies[109] = {'codeLength': 6};
      final challenge = await s.send();
      s.replies[104] = {'enabled': true, 'email': _address};
      expect(await s.confirm(challenge), isTrue);
      expect(s.payloads[110], {
        'trackId': 'password-verified',
        'verifyCode': _code,
      });
    },
  );

  test(
    'Invalid input or disabled protection never requests an email',
    () async {
      final s = _EmailServer();
      await expectLater(s.send(current: ''), rejected);
      await expectLater(s.send(email: 'missing-at.invalid'), rejected);
      await expectLater(s.send(email: 'owner@exa mple.invalid'), rejected);
      await expectLater(
        s.send(expected: AccountPasswordStatus.disabled),
        rejected,
      );
      expect(s.ops, isEmpty);
      s.replies[104] = {'enabled': false};
      await expectLater(s.send(), rejected);
      expect(s.ops, [104]);
    },
  );

  test(
    'No address sent after failed verification or ownership change',
    () async {
      for (final op in [104, 112, 113]) {
        for (final s in [
          _EmailServer()..deny = op,
          _EmailServer()..timeout = op,
          _EmailServer()..newOwnerAfter = op,
          _EmailServer()..reconnectAfter = op,
        ]) {
          await expectLater(s.send(), rejected);
          expect(s.ops.last, op);
          expect(s.payloads.toString(), isNot(contains(_address)));
        }
      }
    },
  );

  test('A failed or ambiguous send is never retried automatically', () async {
    for (final s in [
      _EmailServer()..deny = 109,
      _EmailServer()..timeout = 109,
      _EmailServer()..newOwnerAfter = 109,
      _EmailServer()..reconnectAfter = 109,
      _EmailServer()..replies[109] = {},
      _EmailServer()..replies[109] = {'codeLength': 6, 'trackId': ''},
      _EmailServer()..replies[109] = {'codeLength': 0},
      _EmailServer()..replies[109] = {'codeLength': 6, 'ok': false},
    ]) {
      await expectLater(s.send(), rejected);
      await expectLater(s.send(), rejected);
      expect(s.ops, [104, 112, 113, 109]);
    }
  });

  test(
    'Cancellation, a different login or owner invalidates the challenge',
    () async {
      for (final action in ['cancel', 'reconnect', 'other owner']) {
        final s = _EmailServer();
        final challenge = await s.send();
        if (action == 'cancel') s.flow.cancelEmail(challenge);
        if (action == 'reconnect') s.login = Object();
        if (action == 'other owner') s.owner = 44;
        await expectLater(s.confirm(challenge), rejected);
        expect(s.ops, [104, 112, 113, 109]);
      }
    },
  );

  test('Code must be numeric and match the server length', () async {
    for (final code in ['', '1234', '00073a', '0007321']) {
      final s = _EmailServer();
      final challenge = await s.send();
      await expectLater(s.confirm(challenge, code), rejected);
      expect(s.ops, [104, 112, 113, 109]);
    }
  });

  test(
    'A denied or lost confirmation cannot be replayed or leak inputs',
    () async {
      for (final s in [
        _EmailServer()..deny = 110,
        _EmailServer()..timeout = 110,
        _EmailServer()..newOwnerAfter = 110,
        _EmailServer()..reconnectAfter = 110,
        _EmailServer()..replies[110] = {'verified': false, 'error': _echo},
        _EmailServer()..replies[110] = {'valid': false},
        _EmailServer()..replies[110] = {'blockingDuration': 60},
      ]) {
        final challenge = await s.send();
        await expectLater(s.confirm(challenge), rejected);
        await expectLater(s.confirm(challenge), rejected);
        expect(s.ops, [104, 112, 113, 109, 110]);
      }
    },
  );

  test(
    'An email echoed at 110 does not prove binding without a fresh 104',
    () async {
      for (final reply in [
        null,
        {},
        {'enabled': true},
        {'enabled': false, 'email': _address},
        {'enabled': true, 'email': 'someone@example.invalid'},
        {'enabled': true, 'email': 'o***@example.invalid'},
        {'enabled': true, 'email': _address, 'error': _echo},
      ]) {
        final s = _EmailServer();
        final challenge = await s.send();
        s.replies[104] = reply;
        expect(await s.confirm(challenge), isFalse);
        expect(s.ops, [104, 112, 113, 109, 110, 104]);
      }
    },
  );

  test(
    'The final status belongs to the initiating session and owner',
    () async {
      for (final action in ['reject', 'timeout', 'reconnect', 'other owner']) {
        final s = _EmailServer();
        final challenge = await s.send();
        s.replies[104] = {'enabled': true, 'email': _address};
        if (action == 'reject') s.deny = 104;
        if (action == 'timeout') s.timeout = 104;
        if (action == 'reconnect') s.reconnectAfter = 104;
        if (action == 'other owner') s.newOwnerAfter = 104;
        expect(await s.confirm(challenge), isFalse);
        expect(s.ops, [104, 112, 113, 109, 110, 104]);
      }
    },
  );
}
