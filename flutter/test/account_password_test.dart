import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/ui/screens/account_password_screen.dart';

import 'password_test_login.dart';

class _Server {
  Object? login = Object();
  int? owner = 42;
  final ops = <int>[];
  final data = <int, Map<String, Object?>>{};
  final response = <int, Object?>{
    104: {
      'password': {'enabled': true},
    },
    112: {'trackId': 'start'},
    113: {'trackId': 'verified'},
    111: null,
  };
  int? changeAfter;
  int? switchOwnerAfter;
  Stream<MaxConnectionState>? changes;
  int? reject;
  int? timeout;
  void Function()? afterSet;
  late final flow = AccountPasswordFlow(
    session: () => login,
    owner: () => owner,
    connectionChanges: changes,
    request: (session, op, payload) async {
      expect(identical(session, login), isTrue);
      ops.add(op);
      data[op] = payload;
      if (timeout == op) throw Exception('private input');
      if (changeAfter == op) login = Object();
      if (switchOwnerAfter == op) owner = 91;
      if (op == 111) afterSet?.call();
      return MaxFrame(
        cmd: op == reject ? 3 : 1,
        seq: ops.length,
        opcode: op,
        body: Uint8List(0),
        decoded: response[op],
      );
    },
  );

  Future<void> submit({
    bool enabled = true,
    String? current,
    String hint = '',
  }) => flow.save(
    login: login!,
    expected:
        enabled
            ? AccountPasswordStatus.enabled
            : AccountPasswordStatus.disabled,
    current: current ?? (enabled ? 'Old0!a' : ''),
    password: 'New1!a',
    hint: hint,
  );
}

void main() {
  final rejected = throwsA(isA<AccountPasswordError>());

  _Server missingStatus() =>
      _Server()
        ..response[104] = {}
        ..response[16] = {
          'profile': {
            'contact': {'id': 42},
          },
        };

  _Server emptyOptions(Object login) =>
      missingStatus()
        ..login = login
        ..response[16] = {
          'profile': {
            'contact': {'id': 42},
            'profileOptions': <int>[],
          },
        };

  Future<void> createFromProfile(_Server s) => s.flow.save(
    login: s.login!,
    expected: AccountPasswordStatus.noPasswordOption,
    password: 'New1!a',
    current: '',
  );

  Future<void> changeExisting(_Server s, {String current = 'Current0!'}) =>
      s.flow.save(
        login: s.login!,
        expected: AccountPasswordStatus.unreported,
        password: 'Replacement1!',
        current: current,
      );

  test(
    'Unreported status allows only a verified change on the same profile',
    () async {
      final s = missingStatus();
      expect(await s.flow.readStatus(), AccountPasswordStatus.unreported);
      expect(s.ops, [104, 16]);
      await expectLater(changeExisting(s, current: ''), rejected);
      expect(s.ops, [104, 16]);
      await changeExisting(s);
      expect(s.ops, [104, 16, 104, 16, 112, 113, 111]);
      expect(s.data[113], {'trackId': 'start', 'password': 'Current0!'});
      expect(s.data[111], {
        'trackId': 'verified',
        'password': 'Replacement1!',
        'expectedCapabilities': [1],
      });
    },
  );

  test(
    'Changing with missing status stops before SET on every uncertain check',
    () async {
      for (final s in [
        missingStatus()..response[104] = {'enabled': false},
        missingStatus()..response[104] = {'enabled': null},
        missingStatus()..response[104] = {'password': false},
        missingStatus()
          ..response[104] = {
            'enabled': false,
            'password': {'enabled': true},
          },
        missingStatus()
          ..response[16] = {
            'contact': {'id': 42},
            'profileOptions': ['2'],
          },
        missingStatus()..reject = 104,
        missingStatus()..reject = 16,
        missingStatus()..timeout = 113,
        missingStatus()..reject = 113,
        missingStatus()
          ..response[113] = {'trackId': 'verified', 'blockingDuration': 6},
        missingStatus()
          ..response[113] = {'trackId': 'verified', 'verified': false},
        missingStatus()
          ..response[113] = {'trackId': 'verified', 'valid': false},
        missingStatus()..response[113] = {'trackId': 'verified', 'ok': 0},
        missingStatus()..response[113] = {'trackId': ' '},
        for (final op in [104, 16, 112, 113]) missingStatus()..changeAfter = op,
        for (final op in [104, 16, 112, 113])
          missingStatus()..switchOwnerAfter = op,
      ]) {
        await expectLater(changeExisting(s), rejected);
        expect(s.ops, isNot(contains(111)));
        expect(s.data.values.toString(), isNot(contains('Replacement1!')));
      }
      final blocked = missingStatus()..response[111] = {'blockingDuration': 60};
      await expectLater(changeExisting(blocked), rejected);
      expect(blocked.ops, [104, 16, 112, 113, 111]);
    },
  );

  testWidgets(
    'Help and change form send no secret until submit and clear on sign-out',
    (tester) async {
      final changes = StreamController<MaxConnectionState>.broadcast();
      addTearDown(changes.close);
      final s = missingStatus()..changes = changes.stream;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountPasswordFlowProvider.overrideWithValue(s.flow)],
          child: const MaterialApp(
            home: AccountPasswordScreen(maskedPhone: '•••• 0000'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('•••• 0000'), findsOneWidget);
      expect(find.text('Статус неизвестен'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.byTooltip('Как изменить пароль'));
      await tester.pumpAndSettle();
      expect(find.textContaining('У меня есть пароль'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('У меня есть пароль'));
      await tester.pumpAndSettle();
      expect(find.text('Установить пароль'), findsNothing);
      expect(find.text('Изменить пароль'), findsOneWidget);
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(4));
      final controller = tester.widget<TextField>(fields.first).controller!;
      await tester.enterText(fields.first, 'Local0!');
      expect(s.ops, [104, 16]);
      s.login = null;
      changes.add(MaxConnectionState.disconnected);
      await tester.pumpAndSettle();
      expect(controller.text, isEmpty);
      expect(fields, findsNothing);
      expect(find.text('У меня есть пароль'), findsNothing);
      expect(s.ops, [104, 16]);
    },
  );

  test(
    'Only a fresh profile with a positive flag confirms omitted status',
    () async {
      for (final wrapped in [true, false]) {
        final profile = {
          'contact': {'id': 42},
          'profileOptions': [1, 2, 4],
        };
        final s =
            _Server()
              ..owner = 42
              ..response[104] = {'password': {}}
              ..response[16] = wrapped ? {'profile': profile} : profile;
        expect(await s.flow.enabled(), isTrue);
        expect(s.ops, [104, 16]);
        expect(s.data[16], isEmpty);
        s.response[16] = {
          'contact': {'id': 42},
          'profileOptions': [1],
        };
        await expectLater(s.submit(), rejected);
        expect(s.ops, [104, 16, 104, 16]);
      }
    },
  );

  test(
    'Only an explicit empty list on a mobile login permits first setup',
    () async {
      for (final platform in ['ANDROID', 'IOS']) {
        final s = emptyOptions(await passwordTestLogin(platform));
        if (platform == 'IOS') {
          s.response[16] = {
            'contact': {'id': 42},
            'profileOptions': [],
          };
        }
        final status = await s.flow.readStatus();
        expect(status, AccountPasswordStatus.noPasswordOption);
        expect(status.canVerify, isFalse);
        expect(s.flow.canCreate(status), isTrue);
        expect(s.flow.canCreate(AccountPasswordStatus.enabled), isFalse);
        expect(s.flow.canCreate(AccountPasswordStatus.unreported), isFalse);
        expect(await s.flow.enabled(), isFalse);
        await expectLater(
          s.flow.requestEmailCode(
            login: s.login!,
            expected: status,
            current: 'New1!a',
            email: 'qa@example.org',
          ),
          rejected,
        );
        expect(s.ops, [104, 16, 104, 16]);
        s.ops.clear();
        s.afterSet = () {
          s.response[16] = {
            'contact': {'id': 42},
            'profileOptions': [2],
          };
        };
        await createFromProfile(s);
        expect(s.ops, [104, 16, 112, 111, 104, 16]);
        expect(s.data[112], {'type': 0});
        expect(s.data[111], {
          'trackId': 'start',
          'password': 'New1!a',
          'expectedCapabilities': [0],
        });
      }
    },
  );

  test(
    'WEB, unknown and ownerless sessions cannot create a password',
    () async {
      final mobile = await passwordTestLogin('ANDROID');
      final web = await passwordTestLogin('WEB');
      for (final s in [
        emptyOptions(web),
        emptyOptions(Object()),
        for (final owner in [null, 0, -1]) emptyOptions(mobile)..owner = owner,
      ]) {
        expect(s.flow.canCreate(AccountPasswordStatus.disabled), isFalse);
        expect(
          s.flow.canCreate(AccountPasswordStatus.noPasswordOption),
          isFalse,
        );
        await expectLater(s.submit(enabled: false), rejected);
        await expectLater(createFromProfile(s), rejected);
        expect(s.ops, isEmpty);
      }
      // The original web login can still verify an existing password.
      final s = _Server()..login = web;
      await s.submit();
      expect(s.ops, [104, 112, 113, 111]);
      expect(s.data[111]?['expectedCapabilities'], [1]);
      expect(s.flow.web, isTrue);
    },
  );

  test('Setup rechecks the exact status and owner before sending', () async {
    final login = await passwordTestLogin('IOS');
    for (final s in [
      emptyOptions(login)..response[104] = {'enabled': true},
      emptyOptions(login)..response[104] = {'enabled': false},
      emptyOptions(login)
        ..response[104] = {
          'password': {'hint': 'synthetic'},
        },
      emptyOptions(login)..response[104] = {'email': 'qa@example.org'},
      emptyOptions(login)
        ..response[16] = {
          'contact': {'id': 42},
          'profileOptions': [2],
        },
      emptyOptions(login)
        ..response[16] = {
          'contact': {'id': 42, 'phone': '+10000000000'},
        },
      for (final op in [104, 16, 112]) ...[
        emptyOptions(login)..changeAfter = op,
        emptyOptions(login)..switchOwnerAfter = op,
        emptyOptions(login)..reject = op,
        emptyOptions(login)..timeout = op,
      ],
    ]) {
      await expectLater(createFromProfile(s), rejected);
      expect(s.ops, isNot(contains(111)));
      expect(s.data.values.toString(), isNot(contains('New1!a')));
    }
  });

  test('Contradictory replies at any level cannot authorize setup', () async {
    final login = await passwordTestLogin('ANDROID');
    for (final denial in [
      {'error': 'private'},
      {
        'errors': ['private'],
      },
      {'errorCode': 401},
      {'errorMessage': 'private'},
      {'success': false},
      {'ok': false},
      {'valid': false},
      {'verified': false},
      {'blockingDuration': 60},
      {'blockingDuration': -1},
    ]) {
      for (final s in [
        emptyOptions(login)..response[104] = {'password': denial},
        emptyOptions(login)
          ..response[16] = {
            'profile': {
              ...denial,
              'contact': {'id': 42},
              'profileOptions': [],
            },
          },
        emptyOptions(login)
          ..response[16] = {
            'contact': {'id': 42, ...denial},
            'profileOptions': [],
          },
        emptyOptions(login)..response[112] = {'trackId': 'start', ...denial},
      ]) {
        await expectLater(createFromProfile(s), rejected);
        expect(s.ops, isNot(contains(111)));
      }
      final s = emptyOptions(login)
        ..response[111] = {'enabled': true, 'password': denial};
      await expectLater(createFromProfile(s), rejected);
      expect(s.ops, [104, 16, 112, 111]);
    }
  });

  test('A missing or ambiguous setup confirmation is never retried', () async {
    final login = await passwordTestLogin('IOS');
    for (final s in [
      emptyOptions(login),
      emptyOptions(login)..timeout = 111,
      emptyOptions(login)..changeAfter = 111,
      emptyOptions(login)..switchOwnerAfter = 111,
      emptyOptions(login)..response[111] = {'enabled': false},
    ]) {
      await expectLater(
        createFromProfile(s),
        throwsA(
          isA<AccountPasswordError>().having((e) => e.stop, 'stop', true),
        ),
      );
      await expectLater(createFromProfile(s), rejected);
      expect(s.ops.where((op) => op == 111), hasLength(1));
    }
  });

  test(
    'Missing, malformed and wrong-owner flags never authorize setup',
    () async {
      final login = await passwordTestLogin('ANDROID');
      for (final profile in [
        {
          'contact': {'id': 44},
          'profileOptions': [2],
        },
        {
          'contact': {'id': 42},
          'profileOptions': ['2'],
        },
        {
          'contact': {'id': 42},
          'profileOptions': [2, null],
        },
        {
          'contact': {'id': 43},
          'profileOptions': [],
        },
        {'id': 42, 'profileOptions': []},
        {
          'contact': {'id': '42'},
          'profileOptions': [],
        },
        {
          'contact': {
            'id': 42,
            'profileOptions': [2],
          },
          'profileOptions': [],
        },
        {
          'profileOptions': [2],
          'profile': {
            'contact': {'id': 42},
            'profileOptions': [],
          },
        },
        {
          'contact': {'id': 42},
          'profileOptions': [],
          'password': {'enabled': true},
        },
        {
          'contact': {'id': 42},
        },
        {
          'profileOptions': [2],
        },
      ]) {
        final s = emptyOptions(login)..response[16] = profile;
        await expectLater(createFromProfile(s), rejected);
        expect(s.ops, [104, 16]);
      }
    },
  );

  test(
    'Indirect profile evidence never grants setup, even on a mobile login',
    () async {
      final login = await passwordTestLogin('IOS');
      for (final profile in [
        {
          'contact': {'id': 42},
          'profileOptions': [1, 5],
        },
        {
          'contact': {
            'id': 42,
            'names': [
              {'firstName': 'Тест'},
            ],
          },
        },
        {
          'contact': {'id': 42, 'phone': '+10000000000'},
        },
      ]) {
        final s = emptyOptions(login)..response[16] = {'profile': profile};
        expect(await s.flow.readStatus(), AccountPasswordStatus.offInProfile);
        expect(s.flow.canCreate(AccountPasswordStatus.offInProfile), isFalse);
        expect(await s.flow.enabled(), isFalse);
        await expectLater(
          s.flow.save(
            login: s.login!,
            expected: AccountPasswordStatus.offInProfile,
            password: 'Try123!a',
            current: '',
          ),
          rejected,
        );
        await expectLater(
          s.flow.requestEmailCode(
            login: s.login!,
            expected: AccountPasswordStatus.offInProfile,
            current: 'Try123!a',
            email: 'qa@example.org',
          ),
          rejected,
        );
        await expectLater(s.submit(enabled: false), rejected);
        expect(s.ops, [104, 16, 104, 16, 104, 16]);
      }
    },
  );

  test(
    'A partial, contradictory or mixed profile cannot assert password off',
    () async {
      for (final profile in [
        {
          'contact': {'id': 42, 'names': []},
        },
        {
          'contact': {'id': 42},
          'profileOptions': [3, 4],
        },
        {
          'contact': {'id': 42},
          'profileOptions': null,
        },
        {
          'contact': {'id': 42},
          'profileOptions': [0],
        },
        {
          'contact': {'id': 42},
          'profileOptions': [-1],
        },
        {
          'contact': {'id': 42},
          'profileOptions': [],
          'id': 19,
        },
        {
          'contact': {'id': 42, 'errorCode': 401},
          'profileOptions': [],
        },
      ]) {
        final s = missingStatus()..response[16] = {'profile': profile};
        await expectLater(s.flow.enabled(), rejected);
        expect(s.ops, [104, 16]);
      }
      final s =
          missingStatus()
            ..response[104] = {
              'password': {'hint': 'synthetic'},
            }
            ..response[16] = {
              'contact': {'id': 42},
              'profileOptions': [],
            };
      expect(await s.flow.readStatus(), AccountPasswordStatus.unreported);
    },
  );

  testWidgets(
    'Refresh goes from unknown to profile off and then enabled without a write',
    (t) async {
      final s = missingStatus();
      await t.pumpWidget(
        ProviderScope(
          overrides: [accountPasswordFlowProvider.overrideWithValue(s.flow)],
          child: const MaterialApp(home: AccountPasswordScreen()),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('У меня есть пароль'));
      await t.pumpAndSettle();
      expect(find.text('Статус неизвестен'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, 'SyntheticOnly1!');
      await t.tap(find.text('Вернуться к выбору'));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      s.response[16] = {
        'contact': {'id': 42},
        'profileOptions': [1],
      };
      await t.tap(find.text('Проверить ещё раз'));
      await t.pumpAndSettle();
      expect(find.text('Пароль не установлен'), findsOneWidget);
      expect(find.text('У меня есть пароль'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      s.response[16] = {
        'contact': {'id': 42},
        'profileOptions': [2],
      };
      await t.tap(find.text('Проверить ещё раз'));
      await t.pumpAndSettle();
      expect(find.text('Пароль установлен'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await t.tap(find.text('Изменить пароль'));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField).first).controller!.text,
        isEmpty,
      );
      expect(s.ops, [104, 16, 104, 16, 104, 16]);
    },
  );

  test('Status denial and session change stop the profile fallback', () async {
    final s =
        _Server()
          ..owner = 42
          ..reject = 104
          ..response[104] = {}
          ..response[16] = {
            'contact': {'id': 42},
            'profileOptions': [2],
          };
    await expectLater(s.flow.enabled(), rejected);
    expect(s.ops, [104]);
    s.reject = null;
    s.changeAfter = 16;
    await expectLater(s.submit(), rejected);
    expect(s.ops, [104, 104, 16]);
  });

  test('Read errors are distinct and never expose server text', () async {
    final cases = [
      (_Server()..reject = 104, 'Запрос отклонён'),
      (_Server()..timeout = 104, 'Нет ответа'),
      (
        _Server()
          ..owner = null
          ..response[104] = {'password': {}},
        'Статус неизвестен',
      ),
      (
        _Server()..response[104] = {'enabled': 'private input'},
        'Ошибка ответа',
      ),
      (
        _Server()..response[104] = {'enabled': true, 'errorCode': 403},
        'Запрос отклонён',
      ),
    ];
    for (final (server, status) in cases) {
      await expectLater(
        server.flow.enabled(),
        throwsA(
          isA<AccountPasswordError>()
              .having((e) => e.status, 'status', status)
              .having(
                (e) => e.message,
                'redacted',
                isNot(contains('private input')),
              ),
        ),
      );
      expect(server.ops, [104]);
    }
  });

  test('Password state is decoded only from a valid full frame', () async {
    final login = Object();
    final body = MaxCodec.frame(
      seq: 1,
      opcode: 104,
      payload: {
        'password': {'enabled': true},
      },
    ).sublist(10);
    var corrupt = false;
    final flow = AccountPasswordFlow(
      session: () => login,
      request:
          (_, op, payload) async => MaxFrame(
            cmd: 1,
            seq: 1,
            opcode: op,
            body: corrupt ? Uint8List.fromList([0xc1, ...body]) : body,
            decoded: {'enabled': false},
          ),
    );
    expect(await flow.enabled(), isTrue);
    corrupt = true;
    await expectLater(flow.enabled(), rejected);
  });

  test(
    'An explicit denial contradicting the success frame stops the flow',
    () async {
      final limited =
          _Server()
            ..response[113] = {'trackId': 'invalid', 'blockingDuration': 90};
      await expectLater(limited.submit(), rejected);
      expect(limited.ops, [104, 112, 113]);
      for (final denial in [
        {'enabled': false},
        {
          'password': {'enabled': false},
        },
        {'success': false},
        {'error': 'rejected'},
        'undecodable',
      ]) {
        final s = _Server()..response[111] = denial;
        await expectLater(s.submit(), rejected);
        expect(s.ops, [104, 112, 113, 111]);
      }
    },
  );

  test('An offline form never assumes the password is disabled', () async {
    final s = _Server()..login = null;
    await expectLater(s.flow.enabled(), rejected);
    expect(s.ops, isEmpty);
  });

  test('Password update binds the new track and one UPDATE action', () async {
    final server = _Server();
    await server.submit();
    expect(server.ops, [104, 112, 113, 111]);
    expect(server.data[112], {'type': 0});
    expect(server.data[113], {'trackId': 'start', 'password': 'Old0!a'});
    expect(server.data[111], {
      'trackId': 'verified',
      'password': 'New1!a',
      'expectedCapabilities': [1],
    });
  });

  test('An explicit disabled flag allows setup on a mobile login', () async {
    final server =
        _Server()
          ..login = await passwordTestLogin('IOS')
          ..response[104] = {'enabled': false}
          ..response[111] = {
            'password': {'enabled': true},
          };
    expect(server.flow.canCreate(AccountPasswordStatus.disabled), isTrue);
    await server.submit(enabled: false);
    expect(server.ops, [104, 112, 111]);
    expect(server.data[111]?['expectedCapabilities'], [0]);
  });

  testWidgets('Initial setup offers email separately, without sending a code', (
    t,
  ) async {
    final s =
        _Server()
          ..login = await passwordTestLogin('ANDROID')
          ..response[104] = {
            'password': {'enabled': false},
          };
    s.afterSet = () => s.response[104] = {'enabled': true};
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountPasswordFlowProvider.overrideWithValue(s.flow)],
        child: const MaterialApp(home: AccountPasswordScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Текущий пароль'), findsNothing);
    expect(find.text('Изменить пароль'), findsNothing);
    expect(find.text('Пароль не установлен'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await t.tap(find.text('Установить пароль'));
    await t.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    await t.enterText(fields.at(0), 'Initial0!');
    await t.enterText(fields.at(1), 'Initial0!');
    expect(s.ops, [104]);
    final set = find.text('Установить пароль');
    await t.ensureVisible(set);
    await t.tap(set);
    await t.pumpAndSettle();
    expect(s.ops, [104, 104, 112, 111, 104]);
    expect(s.data[111]?['expectedCapabilities'], [0]);
    expect(find.text('Пароль установлен'), findsOneWidget);
    expect(find.text('Позже'), findsOneWidget);
    await t.tap(find.text('Привязать почту'));
    await t.pumpAndSettle();
    expect(find.text('Почта для восстановления'), findsOneWidget);
    expect(find.text('Получить код'), findsOneWidget);
    expect(find.text('Initial0!'), findsNothing);
    expect(s.ops, [104, 104, 112, 111, 104]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'An existing password can verify email without exposing a setup path',
    (t) async {
      final s = missingStatus();
      await t.pumpWidget(
        ProviderScope(
          overrides: [accountPasswordFlowProvider.overrideWithValue(s.flow)],
          child: const MaterialApp(home: AccountPasswordScreen()),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Привязать или изменить почту'));
      await t.pumpAndSettle();
      expect(find.text('Текущий пароль'), findsOneWidget);
      expect(find.text('Электронная почта'), findsOneWidget);
      expect(find.text('Установить пароль'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(s.ops, [104, 16]);
      expect(t.takeException(), isNull);
    },
  );

  test('Unknown, stale or rejected status never grants SET', () async {
    final login = await passwordTestLogin('ANDROID');
    for (final status in [
      null,
      {},
      {'enabled': 0},
      {'enabled': true},
      {'password': null, 'enabled': false},
      {'error': 'private', 'enabled': false},
    ]) {
      final s =
          missingStatus()
            ..login = login
            ..response[104] = status;
      await expectLater(s.submit(enabled: false), rejected);
      expect(s.ops, status is Map && status.isEmpty ? [104, 16] : [104]);
    }
  });

  test('Missing current password or revealing hint sends nothing', () async {
    final s = _Server();
    await expectLater(s.submit(current: ''), rejected);
    await expectLater(s.submit(hint: 'my Old0!a'), rejected);
    await expectLater(s.submit(hint: 'New1!a'), rejected);
    expect(s.ops, isEmpty);
  });

  test('An unconfirmed current password never advances to SET', () async {
    for (final check in [
      {},
      {'trackId': ' '},
      {'trackId': 'second', 'error': 'private'},
      {'trackId': 'invalid', 'success': false},
    ]) {
      final s = _Server()..response[113] = check;
      await expectLater(s.submit(), rejected);
      expect(s.ops, [104, 112, 113]);
    }
    final refused = _Server()..reject = 113;
    await expectLater(refused.submit(), rejected);
    expect(refused.ops, [104, 112, 113]);
  });

  test(
    'Blocking interval from MAX takes priority and hides response content',
    () async {
      final s =
          _Server()
            ..reject = 113
            ..response[113] = {
              'error': 'private input',
              'blockingDuration': 600,
            };
      await expectLater(
        s.submit(),
        throwsA(
          isA<AccountPasswordError>()
              .having((e) => e.message, 'from MAX', contains('600'))
              .having(
                (e) => e.message,
                'redacted',
                isNot(contains('private input')),
              ),
        ),
      );
      await expectLater(s.submit(), rejected);
      expect(s.ops, [104, 112, 113]);
    },
  );

  test('Each submission remains bound to its original login', () async {
    for (final op in [104, 112, 113, 111]) {
      final s = _Server()..changeAfter = op;
      await expectLater(s.submit(), rejected);
      expect(s.ops.last, op);
    }
  });

  test(
    'Duplicate tap and lost write acknowledgement do not repeat a request',
    () async {
      final s = _Server()..timeout = 111;
      final f = s.submit();
      await expectLater(s.submit(), rejected);
      await expectLater(
        f,
        throwsA(
          isA<AccountPasswordError>()
              .having((e) => e.stop, 'stop', isTrue)
              .having(
                (e) => e.message,
                'redacted',
                isNot(contains('private input')),
              ),
        ),
      );
      await expectLater(s.submit(), rejected);
      expect(s.ops, [104, 112, 113, 111]);
    },
  );

  testWidgets(
    'No submission before explicit action and matching confirmation',
    (tester) async {
      final s = _Server();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountPasswordFlowProvider.overrideWithValue(s.flow)],
          child: MaterialApp(
            home: Builder(
              builder:
                  (context) => Scaffold(
                    body: TextButton(
                      onPressed:
                          () => Navigator.push<bool>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const AccountPasswordScreen(),
                            ),
                          ),
                      child: const Text('open'),
                    ),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Пароль установлен'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Установить пароль'), findsNothing);
      await tester.tap(find.text('Изменить пароль'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(4));
      for (final i in [0, 1, 2]) {
        expect(tester.widget<TextField>(fields.at(i)).obscureText, isTrue);
      }
      await tester.enterText(fields.at(0), 'Old0!a');
      await tester.enterText(fields.at(1), 'New1!a');
      await tester.enterText(fields.at(2), 'wrong');
      final button = find.text('Изменить пароль');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Пароли не совпадают'), findsOneWidget);
      expect(s.ops, [104]);
      await tester.enterText(fields.at(2), 'New1!a');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(s.ops, [104, 104, 112, 113, 111]);
      expect(find.text('open'), findsOneWidget);
      expect(find.text('Пароль изменён'), findsOneWidget);
    },
  );
}
