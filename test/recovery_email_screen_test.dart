import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/ui/screens/recovery_email_screen.dart';

const _email = 'sample@example.org';
const _current = 'Test0!X';
const _digits = '012345';

class _Server {
  Object login = Object();
  final events = StreamController<MaxConnectionState>.broadcast();
  final ops = <int>[];
  bool? result;
  int? reject;
  bool reportAddress = true;
  Completer<void>? send;
  Completer<void>? confirm;

  late final flow = AccountPasswordFlow(
    session: () => login,
    owner: () => 42,
    connectionChanges: events.stream,
    request: (session, op, data) async {
      expect(identical(login, session), isTrue);
      ops.add(op);
      if (op == 109) {
        expect(data, {'trackId': 'verified', 'email': _email});
        await send?.future;
      }
      if (op == 110) {
        expect(data, {'trackId': 'mail', 'verifyCode': _digits});
        await confirm?.future;
      }
      return MaxFrame(
        cmd: reject == op ? 3 : 1,
        seq: ops.length,
        opcode: op,
        body: Uint8List(0),
        decoded: switch (op) {
          104 => {
            'password': {
              'enabled': true,
              if (reportAddress && ops.contains(110)) 'email': _email,
            },
          },
          112 => {'trackId': 'start'},
          113 => {'trackId': 'verified'},
          109 => {'trackId': 'mail', 'codeLength': 6},
          110 => null,
          _ => throw StateError('Unexpected operation'),
        },
      );
    },
  );
}

Future<_Server> _open(WidgetTester t) async {
  final server = _Server();
  addTearDown(server.events.close);
  await t.pumpWidget(
    MaterialApp(
      home: Builder(
        builder:
            (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  server.result = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder:
                          (_) => RecoveryEmailScreen(
                            flow: server.flow,
                            login: server.login,
                            expected: AccountPasswordStatus.enabled,
                            maskedPhone: '•••• 1234',
                          ),
                    ),
                  );
                },
                child: const Text('Start'),
              ),
            ),
      ),
    ),
  );
  await t.tap(find.text('Start'));
  await t.pumpAndSettle();
  expect(find.textContaining('•••• 1234'), findsOneWidget);
  expect(server.ops, isEmpty);
  return server;
}

Future<void> _enterCredentials(WidgetTester t) async {
  final fields = find.byType(TextField);
  expect(fields, findsNWidgets(2));
  expect(t.widget<TextField>(fields.first).obscureText, isTrue);
  await t.enterText(fields.first, _current);
  await t.enterText(fields.last, _email);
}

Future<void> _request(WidgetTester t) async {
  await _enterCredentials(t);
  await t.tap(find.text('Получить код'));
  await t.pumpAndSettle();
  expect(find.text('Код из письма'), findsOneWidget);
  expect(find.textContaining(_email), findsNothing);
  expect(find.textContaining(_current), findsNothing);
}

void main() {
  for (final verified in [true, false]) {
    testWidgets('Confirm returns true and reports address match $verified', (
      t,
    ) async {
      final s = await _open(t);
      s.reportAddress = verified;
      await _request(t);
      await t.enterText(find.byType(TextField), _digits);
      await t.pump();
      expect(s.ops, [104, 112, 113, 109]);
      await t.tap(find.text('Подтвердить почту'));
      await t.pumpAndSettle();
      expect(s.ops, [104, 112, 113, 109, 110, 104]);
      expect(s.result, isTrue);
      expect(find.text('Start'), findsOneWidget);
      expect(
        find.textContaining(
          verified
              ? 'Почта для восстановления подтверждена'
              : 'Проверить привязку почты не удалось',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_email), findsNothing);
    });
  }

  testWidgets('Invalid input and rejected password never send an email', (
    t,
  ) async {
    final s = await _open(t);
    s.reject = 113;
    await t.tap(find.text('Получить код'));
    await t.pumpAndSettle();
    expect(s.ops, isEmpty);
    await _enterCredentials(t);
    await t.tap(find.text('Получить код'));
    await t.pumpAndSettle();
    expect(s.ops, [104, 112, 113]);
    expect(find.text('Код из письма'), findsNothing);
    expect(find.textContaining(_email), findsNothing);
    expect(find.textContaining(_current), findsNothing);
  });

  testWidgets(
    'Confirmation must be explicit and cannot reuse a rejected code',
    (t) async {
      final s = await _open(t);
      s.reject = 110;
      await _request(t);
      await t.enterText(find.byType(TextField), '01234');
      await t.tap(find.text('Подтвердить почту'));
      await t.pumpAndSettle();
      expect(s.ops, [104, 112, 113, 109]);
      await t.enterText(find.byType(TextField), _digits);
      await t.tap(find.text('Подтвердить почту'));
      await t.pumpAndSettle();
      expect(s.ops, [104, 112, 113, 109, 110]);
      expect(find.text('Получить код'), findsOneWidget);
      expect(find.text('Подтвердить почту'), findsNothing);
      expect(find.textContaining(_digits), findsNothing);
      expect(s.result, isNull);
    },
  );

  testWidgets('Duplicate taps do not resend or reconfirm a code', (t) async {
    final s = await _open(t);
    s.send = Completer<void>();
    s.confirm = Completer<void>();
    await _enterCredentials(t);
    final button = find.byType(FilledButton);
    await t.tap(button);
    await t.pump();
    await t.tap(button);
    expect(s.ops, [104, 112, 113, 109]);
    expect(t.widget<FilledButton>(button).onPressed, isNull);
    s.send!.complete();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), _digits);
    await t.tap(button);
    await t.pump();
    await t.tap(button);
    expect(t.widget<FilledButton>(button).onPressed, isNull);
    expect(s.ops, [104, 112, 113, 109, 110]);
    s.confirm!.complete();
    await t.pumpAndSettle();
    expect(s.ops, [104, 112, 113, 109, 110, 104]);
  });

  testWidgets('Connection change clears all inputs and retires the code', (
    t,
  ) async {
    final s = await _open(t);
    await _request(t);
    await t.enterText(find.byType(TextField), _digits);
    s.login = Object();
    s.events.add(MaxConnectionState.connected);
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining(_digits), findsNothing);
    expect(find.textContaining('Подключение изменилось'), findsOneWidget);
    expect(s.ops, [104, 112, 113, 109]);
    expect(s.result, isNull);
  });
}
