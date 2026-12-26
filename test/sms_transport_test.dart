import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/core/sms_diagnostic.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/l10n/strings.dart';

/// Only the transport is replaced. Both directions use real MessagePack frames.
class _AuthTransport implements MaxTransport {
  final _incoming = StreamController<Uint8List>();
  final sent = <int>[];
  final phoneRequests = <Object?>[];
  final submittedCodes = <Object?>[];
  Map<String, Object?> reply = {};
  int cmd = 1;
  bool invalidPayload = false;

  @override
  Stream<Uint8List> get input => _incoming.stream;

  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final opcode = header.getUint16(4);
    sent.add(opcode);
    if (opcode == MaxOp.authRequest) {
      phoneRequests.add(MaxCodec.tryUnpack(data.sublist(10)));
    }
    if (opcode == MaxOp.authConfirm) {
      final payload = MaxCodec.tryUnpack(data.sublist(10)) as Map;
      submittedCodes.add(payload['verifyCode']);
    }
    final response = MaxCodec.frame(
      seq: header.getUint16(2),
      opcode: opcode,
      payload: reply,
    )..[1] = cmd;
    if (invalidPayload) response.fillRange(10, response.length, 0xc1);
    _incoming.add(response);
  }

  @override
  Future<void> flush() async {}

  @override
  void destroy() => unawaited(_incoming.close());
}

class _Client extends MaxClient {
  _Client(this.transport) : super(deviceIdLoader: () async => 'offline-test');
  final _AuthTransport transport;

  @override
  Future<MaxTransport> openSocket() async => transport;
}

void main() {
  late _AuthTransport transport;
  late _Client client;
  const marker = 'private-fixture';
  final decoy = List.filled(12, marker).join();
  final rejected = throwsA(
    isA<MaxLoginFailed>()
        .having((e) => e.message, 'message', isNot(contains(marker)))
        .having((e) => e.toString(), 'description', isNot(contains(marker))),
  );

  setUp(() async {
    transport = _AuthTransport();
    client = _Client(transport);
    await client.connect(deviceType: 'IOS');
  });
  tearDown(() => client.close());

  test(
    'The first code request uses the UI language on both phone platforms',
    () async {
      final language = uiLanguage;
      addTearDown(() => setUiLanguage(language));
      for (final device in ['IOS', 'ANDROID']) {
        final wire = _AuthTransport();
        final phone = _Client(wire);
        await phone.connect(deviceType: device);
        addTearDown(phone.close);
        wire.reply = {'token': 'offline-challenge'};
        for (final code in languageNames.keys) {
          setUiLanguage(code);
          await phone.startAuthSms('+10000000000');
          expect(wire.phoneRequests.last, {
            'phone': '+10000000000',
            'type': 'START_AUTH',
            'language': code,
          });
        }
        expect(wire.phoneRequests.length, languageNames.length);
      }
    },
  );

  test('SMS request reads the named token with its exact length', () async {
    for (final token in ['short', List.filled(120, 'A').join()]) {
      transport.reply = {'token': token, 'unrelated': decoy};
      final challenge = await client.startAuthSms('+10000000000');
      expect(challenge.token, token);
      expect(challenge.retryIn, isNull);
    }
  });

  test(
    'SMS confirmation uses LOGIN even when other fields are longer',
    () async {
      transport.reply = {
        'token': decoy,
        'tokenAttrs': {
          'OTHER': {'token': decoy},
          'LOGIN': {'token': 'sms-result'},
        },
      };
      final result = await client.confirmSms('challenge', '0012');
      expect(result, (authToken: 'sms-result', trackId: null));
      expect(transport.sent, [MaxOp.init, MaxOp.authConfirm]);
    },
  );

  test('A password challenge takes priority and its ID is opaque', () async {
    transport.reply = {
      'tokenAttrs': {
        'LOGIN': {'token': decoy},
      },
      'passwordChallenge': {'trackId': 'track/opaque'},
    };
    final result = await client.confirmSms('challenge', '0012');
    expect(result, (authToken: null, trackId: 'track/opaque'));
    transport.reply = {
      'token': decoy,
      'tokenAttrs': {
        'LOGIN': {'token': 'password-result'},
      },
    };
    expect(await client.confirm2fa(result.trackId!, 'test'), 'password-result');
    expect(transport.sent, [MaxOp.init, MaxOp.authConfirm, MaxOp.twoFa]);
  });

  test('SMS request rejects malformed tokens and unrelated strings', () async {
    for (final token in [
      null,
      '',
      42,
      [marker],
    ]) {
      transport.reply = {'token': token, 'unrelated': decoy};
      await expectLater(client.startAuthSms('+10000000000'), rejected);
    }
  });

  test('Invalid challenges cannot fall through to LOGIN', () async {
    transport.reply = {
      'passwordChallenge': {'trackId': 42},
      'tokenAttrs': {
        'LOGIN': {'token': decoy},
      },
    };
    await expectLater(client.confirmSms('challenge', '0012'), rejected);
  });

  test('Both confirmation steps require a nested LOGIN string', () async {
    for (final attrs in [
      null,
      {
        'OTHER': {'token': decoy},
      },
      {'LOGIN': decoy},
      {
        'LOGIN': {'token': 42},
      },
      {
        'LOGIN': {'token': ''},
      },
    ]) {
      transport.reply = {'token': decoy, 'tokenAttrs': attrs};
      await expectLater(client.confirmSms('challenge', '0012'), rejected);
      await expectLater(client.confirm2fa('track', 'test'), rejected);
    }
  });

  test('Challenge and login errors have distinct safe descriptions', () async {
    for (final entry
        in {
          'code.expired': AuthIssue.codeExpired,
          'code.invalid': AuthIssue.codeIncorrect,
          'too.many.attempts': AuthIssue.rateLimited,
          'unknown': AuthIssue.codeRejected,
        }.entries) {
      transport.cmd = 3;
      transport.reply = {'error': entry.key, 'localizedMessage': marker};
      await expectLater(
        client.confirmSms('challenge', '0012'),
        throwsA(
          isA<MaxAuthFailure>()
              .having((e) => e.issue, 'issue', entry.value)
              .having((e) => e.message, 'description', isNot(contains(marker))),
        ),
      );
    }
    expect(transport.sent.where((op) => op == MaxOp.authConfirm), hasLength(4));
  });

  test(
    'Empty error markers still require a valid payload and success frame',
    () async {
      for (final marker in [false, 0, '', null]) {
        transport.cmd = 1;
        transport.reply = {'error': marker};
        await expectLater(
          client.confirmSms('challenge', '0012'),
          throwsA(
            isA<MaxAuthFailure>().having(
              (e) => e.issue,
              'issue',
              AuthIssue.codeIncomplete,
            ),
          ),
        );
        transport.reply['tokenAttrs'] = {
          'LOGIN': {'token': 'fixture-only'},
        };
        expect(
          (await client.confirmSms('challenge', '0012')).authToken,
          'fixture-only',
        );
        transport.cmd = 3;
        await expectLater(
          client.confirmSms('challenge', '0012'),
          throwsA(
            isA<MaxAuthFailure>().having(
              (e) => e.issue,
              'issue',
              AuthIssue.codeNoReason,
            ),
          ),
        );
      }
    },
  );

  test('A six-digit confirmation retains leading zeroes on the wire', () async {
    await client.close();
    transport = _AuthTransport();
    client = _Client(transport);
    await client.connect(deviceType: 'WEB');
    transport.reply = {'token': 'fake-challenge'};
    final challenge = await client.startAuthSms('+10000000000');
    transport.reply = {
      'tokenAttrs': {
        'LOGIN': {'token': 'fixture-only'},
      },
    };
    await client.confirmSms(challenge.token, '001234');
    expect(transport.submittedCodes, ['001234']);
    expect(transport.phoneRequests, hasLength(1));
  });

  test('A refusal can include both a reason and a retry delay', () async {
    transport.cmd = 3;
    transport.reply = {
      'error': {'type': 'code.expired', 'retryAfterSeconds': 65},
      'message': marker,
    };
    await expectLater(
      client.confirmSms('challenge', '001234'),
      throwsA(
        isA<MaxAuthFailure>()
            .having((e) => e.issue, 'issue', AuthIssue.codeExpired)
            .having((e) => e.retryIn, 'delay', const Duration(seconds: 65))
            .having((e) => e.message, 'description', isNot(contains(marker))),
      ),
    );
    expect(transport.submittedCodes, ['001234']);
    expect(transport.phoneRequests, isEmpty);
  });

  test(
    'Only local descriptions for nested and alternate error codes',
    () async {
      final cases = [
        (
          3,
          {
            'error': {'code': 'VERIFY_CODE_EXPIRED'},
          },
          AuthIssue.codeExpired,
        ),
        (3, {'errorCode': 'auth-code-invalid'}, AuthIssue.codeIncorrect),
        (
          3,
          {
            'error': {'errorCode': 'VERIFY_CODE_EXPIRED'},
          },
          AuthIssue.codeExpired,
        ),
        (
          3,
          {
            'error': {'type': 'auth.code.incorrect'},
          },
          AuthIssue.codeIncorrect,
        ),
        (
          3,
          {
            'error': {'type': 'too_many_attempts'},
          },
          AuthIssue.rateLimited,
        ),
        (3, {'code': 'verify.code.incorrect'}, AuthIssue.codeIncorrect),
        (
          3,
          {
            'error': {'type': marker},
          },
          AuthIssue.codeRejected,
        ),
        (
          1,
          {
            'error': {'type': 'code.invalid'},
          },
          AuthIssue.codeConflict,
        ),
        (
          3,
          {'error': true, 'errorCode': 'LOGIN.CRED'},
          AuthIssue.codeCredentials,
        ),
        (3, {'error': 'auth.token.expired'}, AuthIssue.codeRequestExpired),
        (3, {'error': marker}, AuthIssue.codeRejected),
        (
          1,
          {'error': false, 'errorCode': 'rate_limited'},
          AuthIssue.rateLimited,
        ),
        (1, {'errorCode': marker}, AuthIssue.codeConflict),
        (
          1,
          {
            'error': {'code': decoy},
          },
          AuthIssue.codeConflict,
        ),
        (1, {'error': true}, AuthIssue.codeConflict),
      ];
      for (final (cmd, payload, expected) in cases) {
        transport.cmd = cmd;
        transport.reply = {
          ...payload,
          'message': marker,
          'tokenAttrs': {
            'LOGIN': {'token': decoy},
          },
        };
        await expectLater(
          client.confirmSms('challenge', '0012'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'issue', expected)
                .having(
                  (e) => e.message,
                  'description',
                  isNot(contains(marker)),
                )
                .having(
                  (e) => e.toString(),
                  'exception',
                  isNot(contains(marker)),
                ),
          ),
        );
      }
      expect(
        transport.sent.where((op) => op == MaxOp.authConfirm),
        hasLength(cases.length),
      );
      expect(transport.sent, isNot(contains(MaxOp.login)));
    },
  );

  test(
    'Code verification reads only explicit reasons on a rejection',
    () async {
      transport.cmd = 3;
      for (final (payload, expected) in <(Map<String, Object?>, AuthIssue)>[
        (
          {
            'error': marker,
            'errorData': {'reason': 'VERIFY_CODE_EXPIRED'},
          },
          AuthIssue.codeExpired,
        ),
        (
          {
            'error': {'reason': 'code.wrong'},
          },
          AuthIssue.codeIncorrect,
        ),
        (
          {
            'error': marker,
            'errorData': {'localizedMessage': 'Неверный код подтверждения!'},
          },
          AuthIssue.codeIncorrect,
        ),
        (
          {'error': marker, 'message': 'Срок действия кода истёк.'},
          AuthIssue.codeExpired,
        ),
        (
          {'error': marker, 'message': 'Слишком много попыток'},
          AuthIssue.rateLimited,
        ),
        (
          {'error': marker, 'message': 'Не исключён неверный код'},
          AuthIssue.codeRejected,
        ),
        (
          {
            'error': marker,
            'message': 'Неверный код.',
            'localizedMessage': 'Срок действия кода истёк.',
          },
          AuthIssue.codeRejected,
        ),
      ]) {
        transport.reply = payload;
        await expectLater(
          client.confirmSms('challenge', '001234'),
          throwsA(
            isA<MaxAuthFailure>().having((e) => e.issue, 'issue', expected),
          ),
        );
      }
      transport.cmd = 1;
      transport.reply = {'error': marker, 'message': 'Неверный код'};
      await expectLater(
        client.confirmSms('challenge', '001234'),
        throwsA(
          isA<MaxAuthFailure>().having(
            (e) => e.issue,
            'conflict',
            AuthIssue.codeConflict,
          ),
        ),
      );
      expect(transport.phoneRequests, isEmpty);
      expect(transport.sent, isNot(contains(MaxOp.login)));
    },
  );

  test(
    'Setup is explicit, never inferred from session or denial words',
    () async {
      transport.cmd = 3;
      for (final (fields, expected) in <(Map<String, Object?>, AuthIssue)>[
        (
          {'error': 'session', 'message': 'denied required'},
          AuthIssue.codeRejected,
        ),
        (
          {'error': 'session', 'message': 'Не требуется установить 2FA.'},
          AuthIssue.codeRejected,
        ),
        (
          {
            'error': 'session',
            'message': 'Вход ограничен. Требуется установить 2FA.',
          },
          AuthIssue.codeSetupRequired,
        ),
        (
          {
            'errorData': {'reason': 'PASSWORD_SETUP_REQUIRED'},
          },
          AuthIssue.codeSetupRequired,
        ),
        (
          {
            'error': {'type': 'password.required'},
          },
          AuthIssue.requestPassword,
        ),
        (
          {
            'error': 'session',
            'localizedMessage': 'Установите пароль для входа.',
          },
          AuthIssue.codeSetupRequired,
        ),
        (
          {
            'error': 'session',
            'message': 'Установите пароль для входа.',
            'localizedMessage': 'Неверный код',
          },
          AuthIssue.codeRejected,
        ),
      ]) {
        transport.reply = {...fields, 'retryAfterSeconds': 60};
        await expectLater(
          client.confirmSms('challenge', '001234'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'issue', expected)
                .having((e) => e.retryIn?.inSeconds, 'preserves wait', 60),
          ),
        );
      }
      expect(transport.phoneRequests, isEmpty);
      expect(transport.sent, isNot(contains(MaxOp.login)));
    },
  );

  test('A conflicting code reply still respects the server delay', () async {
    transport.cmd = 1;
    transport.reply = {
      'error': {'type': 'unknown', 'retryAfterSeconds': 75},
      'message': 'Неверный код',
    };
    await expectLater(
      client.confirmSms('challenge', '001234'),
      throwsA(
        isA<MaxAuthFailure>()
            .having((e) => e.issue, 'conflict', AuthIssue.codeConflict)
            .having((e) => e.retryIn?.inSeconds, 'wait', 75)
            .having((e) => e.smsDiagnostic, 'no refusal detail', isNull),
      ),
    );
    expect(transport.phoneRequests, isEmpty);
    expect(transport.submittedCodes, hasLength(1));
  });

  test('Text alone can yield QA topics without asserting a cause', () async {
    transport.cmd = 3;
    for (final request in [true, false]) {
      for (final hints in [true, false]) {
        transport.reply = {
          'localizedMessage': hints ? 'carrier $marker 001234' : marker,
        };
        try {
          if (request) {
            await client.startAuthSms('+10000000000');
          } else {
            await client.confirmSms('challenge', '001234');
          }
          fail('Expected failure');
        } on MaxAuthFailure catch (e) {
          expect(
            e.issue,
            request ? AuthIssue.requestNoReason : AuthIssue.codeNoReason,
          );
          expect(e.smsDiagnostic != null, inspectSmsRefusals && hints);
          final safe = e.smsDiagnostic?.summary ?? '';
          if (hints && inspectSmsRefusals) expect(safe, contains('carrier'));
          expect(safe, isNot(contains(marker)));
          expect(safe, isNot(contains('001234')));
        }
      }
    }
  });

  test('A server delay does not hide an explicit request refusal', () async {
    transport.cmd = 3;
    transport.reply = {
      'error': 'verification.required',
      'retryAfterSeconds': 70,
    };
    await expectLater(
      client.startAuthSms('+10000000000'),
      throwsA(
        isA<MaxAuthFailure>()
            .having((e) => e.issue, 'issue', AuthIssue.requestCheck)
            .having((e) => e.retryIn?.inSeconds, 'pause', 70),
      ),
    );
    expect(transport.phoneRequests, hasLength(1));
    expect(transport.submittedCodes, isEmpty);
  });

  test('Unrecognized confirmation never exposes a code or raw reply', () async {
    transport.cmd = 3;
    transport.reply = {
      'error': 'verification.denied',
      'message': '001234 $marker +10000000000',
      'token': decoy,
      'errorData': {'code': 'fixture-unique-0001'},
    };
    try {
      await client.confirmSms('fake-challenge', '001234');
      fail('Expected refusal');
    } on MaxAuthFailure catch (e) {
      expect(e.issue, AuthIssue.codeRejected);
      expect(e.smsDiagnostic != null, inspectSmsRefusals);
      if (inspectSmsRefusals) {
        expect(e.smsDiagnostic!.summary, contains('verification.denied'));
      }
      for (final sensitive in [
        '001234',
        marker,
        '+10000000000',
        decoy,
        'fixture-unique-0001',
        'fake-challenge',
      ]) {
        expect(
          '${e.message} ${e.smsDiagnostic?.summary} $e',
          isNot(contains(sensitive)),
        );
      }
    }
    expect(transport.submittedCodes, ['001234']);
    expect(transport.phoneRequests, isEmpty);
  });

  test('No success on mixed error, registration or repeat challenge', () async {
    final result = {
      'LOGIN': {'token': 'test-result'},
    };
    transport.reply = {'error': 'unknown', 'tokenAttrs': result};
    await expectLater(client.confirmSms('challenge', '0012'), rejected);
    transport.reply = {
      'tokenAttrs': {
        'REGISTER': {'token': decoy},
      },
    };
    await expectLater(
      client.confirmSms('challenge', '0012'),
      throwsA(
        isA<MaxAuthFailure>().having(
          (e) => e.issue,
          'issue',
          AuthIssue.registrationRequired,
        ),
      ),
    );
    transport.reply = {
      'tokenAttrs': result,
      'passwordChallenge': {'trackId': 'test'},
    };
    await expectLater(client.confirm2fa('track', 'test'), rejected);
  });

  test(
    'SMS request categorizes replies without retrying or leaking data',
    () async {
      final cases = <(int, Map<String, Object?>, AuthIssue)>[
        (3, {}, AuthIssue.requestNoReason),
        (3, {'localizedMessage': marker}, AuthIssue.requestNoReason),
        (3, {'error': marker}, AuthIssue.requestRejected),
        (3, {'errorCode': 111111}, AuthIssue.requestRejected),
        (
          3,
          {
            'error': {'code': 'invalid_phone'},
          },
          AuthIssue.requestPhone,
        ),
        (3, {'code': 'captcha.required'}, AuthIssue.requestCheck),
        (3, {'message': 'invalid.phone'}, AuthIssue.requestNoReason),
        (1, {'errorCode': marker, 'token': decoy}, AuthIssue.requestConflict),
        (3, {'error': 'too.many.requests'}, AuthIssue.rateLimited),
        (3, {'errorCode': 429}, AuthIssue.rateLimited),
        (
          3,
          {
            'error': {'code': 'Too Many Attempts'},
          },
          AuthIssue.rateLimited,
        ),
        (1, {'errorCode': 'rate_limited'}, AuthIssue.rateLimited),
        (1, {'message': marker}, AuthIssue.requestIncomplete),
      ];
      for (final (cmd, response, issue) in cases) {
        transport.cmd = cmd;
        transport.reply = response;
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'issue', issue)
                .having(
                  (e) => e.message,
                  'no number',
                  isNot(contains('111111')),
                )
                .having((e) => e.message, 'message', isNot(contains(marker))),
          ),
        );
      }
      expect(transport.sent, [
        MaxOp.init,
        ...List.filled(cases.length, MaxOp.authRequest),
      ]);
    },
  );

  test('Only a known explanation qualifies an existing refusal', () async {
    transport.cmd = 3;
    final cases = <(Map<String, Object?>, AuthIssue)>[
      (
        {'localizedMessage': ' Слишком много  попыток. Попробуйте позже! '},
        AuthIssue.rateLimited,
      ),
      (
        {
          'error': {'errorCode': 429},
        },
        AuthIssue.rateLimited,
      ),
      (
        {
          'error': {'type': 'APP_UPDATE_REQUIRED'},
        },
        AuthIssue.requestUpdate,
      ),
      (
        {
          'error': {'message': 'Invalid phone number.'},
        },
        AuthIssue.requestPhone,
      ),
      (
        {'localizedMessage': 'Установите пароль для входа.'},
        AuthIssue.requestPassword,
      ),
      ({'errorCode': 'PASSWORD_SETUP_REQUIRED'}, AuthIssue.requestPassword),
      (
        {'message': 'Требуется дополнительная проверка'},
        AuthIssue.requestCheck,
      ),
      (
        {'message': 'Не требуется дополнительная проверка'},
        AuthIssue.requestRejected,
      ),
      (
        {'message': 'Слишком много попыток. $marker'},
        AuthIssue.requestRejected,
      ),
      (
        {
          'message': 'Too many attempts',
          'localizedMessage': 'Обновите приложение',
        },
        AuthIssue.requestRejected,
      ),
      (
        {'error': 'invalid.phone', 'message': 'Обновите приложение'},
        AuthIssue.requestPhone,
      ),
      (
        {'localizedMessage': decoy, 'message': 111111},
        AuthIssue.requestRejected,
      ),
    ];
    for (final (body, issue) in cases) {
      transport.reply = {'error': marker, 'token': decoy, ...body};
      await expectLater(
        client.startAuthSms('+10000000000'),
        throwsA(
          isA<MaxAuthFailure>()
              .having((e) => e.issue, 'issue', issue)
              .having(
                (e) => e.message,
                'private details',
                isNot(contains(marker)),
              ),
        ),
      );
    }
    transport.cmd = 1;
    transport.reply = {
      'localizedMessage': 'Слишком много попыток',
      'token': 'challenge',
    };
    expect((await client.startAuthSms('+10000000000')).token, 'challenge');
    expect(transport.sent, [
      MaxOp.init,
      ...List.filled(cases.length + 1, MaxOp.authRequest),
    ]);
  });

  test('An unreadable error response never enables verification', () async {
    transport.cmd = 3;
    transport.invalidPayload = true;
    await expectLater(
      client.startAuthSms('+10000000000'),
      throwsA(
        isA<MaxAuthFailure>().having(
          (e) => e.issue,
          'issue',
          AuthIssue.requestUnreadable,
        ),
      ),
    );
    expect(transport.sent, [MaxOp.init, MaxOp.authRequest]);
  });

  test(
    'An unusable positive response still respects the retry window',
    () async {
      transport.cmd = 1;
      for (final (payload, issue, pause)
          in <(Map<String, Object?>, AuthIssue, int)>[
            ({'retryAfterSeconds': 8}, AuthIssue.requestIncomplete, 8),
            (
              {'token': 'invalid value', 'blockingDuration': 9},
              AuthIssue.requestIncomplete,
              9,
            ),
            (
              {'error': 'rate_limited', 'retryAfterSeconds': 8},
              AuthIssue.rateLimited,
              8,
            ),
            (
              {
                'token': decoy,
                'error': {'code': 'unknown', 'blockingDuration': 12},
                'retryAfterSeconds': 8,
              },
              AuthIssue.requestConflict,
              12,
            ),
          ]) {
        transport.reply = payload;
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'condition', issue)
                .having((e) => e.retryIn?.inSeconds, 'retry window', pause),
          ),
        );
      }
    },
  );

  test(
    'An explicit SMS refusal with a delay must not start a challenge',
    () async {
      transport.cmd = 3;
      for (final payload in <Map<String, Object?>>[
        {'error': marker, 'blockingDuration': 22},
        {
          'error': {'code': marker, 'retryAfterSeconds': 22},
        },
        {
          'error': marker,
          'errorData': {'blockingDuration': 22},
          'retryAfterSeconds': 10,
        },
      ]) {
        transport.reply = payload;
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'issue', AuthIssue.rateLimited)
                .having((e) => e.retryIn, 'wait', const Duration(seconds: 22))
                .having(
                  (e) => e.message,
                  'no payload',
                  isNot(contains(marker)),
                ),
          ),
        );
      }
      transport.cmd = 1;
      transport.reply = {'blockingDuration': 22, 'token': 'challenge'};
      final challenge = await client.startAuthSms('+10000000000');
      expect(challenge.token, 'challenge');
      expect(challenge.retryIn, const Duration(seconds: 22));
      expect(transport.sent, [
        MaxOp.init,
        ...List.filled(4, MaxOp.authRequest),
      ]);
    },
  );

  test('A valid code request uses only explicit resend delays', () async {
    for (final (extra, seconds) in <(Map<String, Object?>, int?)>[
      ({'retryAfterSeconds': 7}, 7),
      ({'retryAfterSeconds': 7, 'blockingDuration': 9}, 9),
      ({'retryAfterSeconds': 7, 'blockingDuration': 2}, 7),
      ({'expiry': 30, 'code': 123, 'message': '20'}, null),
      (
        {
          'errorData': {'retryAfterSeconds': 3},
        },
        null,
      ),
      for (final value in [null, 0, -1, 86401, true, '3'])
        ({'blockingDuration': value}, null),
    ]) {
      transport.reply = {'token': 'challenge', ...extra};
      final challenge = await client.startAuthSms('+10000000000');
      expect(challenge.token, 'challenge');
      expect(challenge.retryIn?.inSeconds, seconds);
      expect(challenge.toString(), isNot(contains('challenge')));
    }
  });

  test(
    'Expiry, strings and invalid durations cannot invent a retry time',
    () async {
      transport.cmd = 3;
      for (final value in [null, 0, -1, 999999999, true, '123456', marker]) {
        transport.reply = {
          'error': marker,
          'expiry': 30,
          'blockingDuration': value,
          'code': 111111,
        };
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'issue', AuthIssue.requestRejected)
                .having((e) => e.retryIn, 'no invented delay', isNull),
          ),
        );
      }
    },
  );

  test(
    'Only a qualified known error can explain an existing SMS refusal',
    () async {
      transport.cmd = 3;
      for (final (code, kind) in [
        ('VERIFY_REQUEST_TOO_MANY_ATTEMPTS', AuthIssue.rateLimited),
        ('auth.phone.invalid', AuthIssue.requestPhone),
        ('verify.password.required', AuthIssue.requestPassword),
        ('auth.request.captcha.required', AuthIssue.requestCheck),
        ('private.verify.phone.invalid', AuthIssue.requestRejected),
      ]) {
        transport.reply = {'error': code};
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(isA<MaxAuthFailure>().having((e) => e.issue, 'issue', kind)),
        );
      }
    },
  );

  test(
    'Unsupported client is a refusal of the request, not an SMS delivery problem',
    () async {
      const status = 'client.unsupported.version';
      transport.cmd = 3;
      for (final part in [
        {'error': status},
        {'errorCode': 'CLIENT_UNSUPPORTED_VERSION'},
        {
          'error': {'code': status},
        },
        {
          'error': true,
          'errorData': {'reason': status},
        },
      ]) {
        transport.reply = part;
        await expectLater(
          client.startAuthSms('+10000000000'),
          throwsA(
            isA<MaxAuthFailure>()
                .having((e) => e.issue, 'condition', AuthIssue.requestUpdate)
                .having(
                  (e) => e.smsDiagnostic,
                  'no QA detail for a known failure',
                  isNull,
                ),
          ),
        );
      }
      transport.reply = {'error': 'other', 'message': status};
      await expectLater(
        client.startAuthSms('+10000000000'),
        throwsA(
          isA<MaxAuthFailure>().having(
            (e) => e.issue,
            'text only',
            AuthIssue.requestRejected,
          ),
        ),
      );
      transport.cmd = 1;
      transport.reply = {'token': 'fixture', 'code': status};
      expect((await client.startAuthSms('+10000000000')).token, 'fixture');
    },
  );

  test('An unrelated code in a valid reply cannot block SMS', () async {
    transport.reply = {'code': 429, 'token': 'challenge'};
    expect((await client.startAuthSms('+10000000000')).token, 'challenge');
    expect(transport.sent, [MaxOp.init, MaxOp.authRequest]);
  });

  test('SMS diagnostic retains only a fixed set of topics on refusal', () async {
    transport.cmd = 3;
    transport.reply = {
      'error': {'code': 'private-device-invalid', 'type': 'DEVICE'},
      'errorData': {'reason': 'app', 'localizedMessage': 'Повторите позже.'},
      'message': '999999 $marker, +10000000000, повторите позже',
      'token': 'verification',
      'smsCode': '555555',
    };
    try {
      await client.startAuthSms('+10000000000');
      fail('Expected a refusal');
    } on MaxAuthFailure catch (e) {
      expect(e.issue, AuthIssue.requestRejected);
      expect(e.toString(), 'MaxAuthFailure(requestRejected)');
      if (inspectSmsRefusals) {
        expect(
          e.smsDiagnostic!.summary,
          matches(
            RegExp(
              r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d UTC\nstatus  device / app\nmessage  wait · retry$',
            ),
          ),
        );
      } else {
        expect(e.smsDiagnostic, isNull);
      }
    }
    expect(transport.sent, [MaxOp.init, MaxOp.authRequest]);
  });

  test('Only bounded status terms can appear in the local QA view', () {
    final nested = SmsDiagnostic.fromRefusal({
      'errorData': {'errorCode': 'APP_VERSION_UNSUPPORTED'},
    });
    expect(nested.summary, contains('status  app.version.unsupported\n'));
    for (final value in [
      111111,
      'foo.abc',
      'private-fixture',
      'hello@example.com',
      '000000',
      'secret.123',
      '+10000000000',
      '1111111111111111',
      'app.app.app.app.app.app.app',
      'Любой частный текст',
      {'code': 555555},
    ]) {
      final data = SmsDiagnostic.fromRefusal({'error': value});
      expect(data.summary, isNot(contains(value.toString())));
    }
  });

  test('Server refusals stay private and never trigger a retry', () async {
    transport.cmd = 3;
    transport.reply = {
      'error': '$marker: details',
      'message': marker,
      'localizedMessage': marker,
      'token': decoy,
    };
    await expectLater(client.startAuthSms('+10000000000'), rejected);
    await expectLater(client.confirmSms('challenge', '0012'), rejected);
    await expectLater(client.confirm2fa('track', 'test'), rejected);
    expect(transport.sent, [
      MaxOp.init,
      MaxOp.authRequest,
      MaxOp.authConfirm,
      MaxOp.twoFa,
    ]);
  });
}
