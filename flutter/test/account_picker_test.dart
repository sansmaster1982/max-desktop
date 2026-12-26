import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/repositories/auth_repository.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';
import 'package:maxim_messenger/ui/screens/main_shell.dart';
import 'package:maxim_messenger/ui/widgets/account_picker.dart';

const _a = AccountSummary(id: 10, name: 'Лена', phone: '•••• 1234');
const _b = AccountSummary(id: 20, name: 'Роман', phone: '•••• 4321');

class _Session extends SessionController {
  AuthState flow = AuthState.unauthenticated;
  bool signedIn = true;
  int additions = 0;
  final switches = <int>[];
  // Create the gate inside the widget test's fake clock, not in setUp.
  late final gate = Completer<bool>();

  @override
  SessionState build() => SessionState(
    status: signedIn ? SessionStatus.signedIn : SessionStatus.signedOut,
    authFlow: flow,
  );

  @override
  Future<bool> addAccount() async {
    additions++;
    return false;
  }

  @override
  Future<bool> switchAccount(int id) {
    switches.add(id);
    return gate.future;
  }
}

void main() {
  late _Session session;
  setUp(() => session = _Session());

  Future<void> mount(
    WidgetTester tester,
    List<AccountSummary> accounts, {
    Widget home = const Scaffold(body: AccountPicker(currentId: 10)),
    bool failOnce = false,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(() => session),
          savedAccountsProvider.overrideWith((ref) async {
            if (failOnce) {
              failOnce = false;
              throw StateError('private-storage-error');
            }
            return accounts;
          }),
        ],
        child: MaterialApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('One profile offers add without repeating the header', (t) async {
    await mount(t, [_a]);
    expect(find.text('Лена'), findsNothing);
    await t.tap(find.text('Добавить профиль'));
    await t.pumpAndSettle();
    expect(session.additions, 1);
    expect(find.textContaining('Не удалось добавить профиль'), findsOneWidget);
  });

  testWidgets('No third slot or concurrent switches, retry after failure', (
    t,
  ) async {
    await mount(t, [_a, _b]);
    expect(find.text('Добавить профиль'), findsNothing);
    expect(find.text('Лена'), findsNothing);
    expect(find.text('•••• 4321'), findsOneWidget);
    expect(find.textContaining('активного профиля'), findsOneWidget);
    await t.tap(find.text('Роман'));
    await t.pump();
    await t.tap(find.text('Роман'));
    expect(session.switches, [20]);
    session.gate.complete(false);
    await t.pumpAndSettle();
    expect(find.textContaining('Не удалось переключить'), findsOneWidget);
    await t.tap(find.text('Роман'));
    await t.pumpAndSettle();
    expect(session.switches, [20, 20]);
  });

  testWidgets(
    'Holding Settings highlights the active profile without selecting it',
    (t) async {
      var taps = 0;
      await mount(
        t,
        [_a, _b],
        home: Builder(
          builder:
              (context) => Scaffold(
                bottomNavigationBar: MaxNavigation(
                  index: 2,
                  unreadChats: 0,
                  onSelect: (_) => taps++,
                  onHoldSettings:
                      () => showAccountPicker(context, currentId: 10),
                ),
              ),
        ),
      );
      await t.longPress(find.text('Настройки'));
      await t.pumpAndSettle();
      expect(taps, 0);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await t.tap(find.text('Лена'));
      await t.pumpAndSettle();
      expect(session.switches, isEmpty);
      await t.tap(find.text('Роман'));
      session.gate.complete(false);
      await t.pumpAndSettle();
      expect(session.switches, [20]);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('Signed-out user can return to a saved profile', (t) async {
    session.signedIn = false;
    await mount(t, [_b], home: const LoginScreen());
    await t.tap(find.text('Выбрать профиль'));
    await t.pumpAndSettle();
    expect(find.text('Добавить профиль'), findsNothing);
    expect(find.text('•••• 4321'), findsOneWidget);
    await t.tap(find.text('Роман'));
    session.gate.complete(false);
    await t.pumpAndSettle();
    expect(session.switches, [20]);
    expect(session.additions, 0);
  });

  testWidgets('Fresh login keeps the original form', (t) async {
    session.signedIn = false;
    await mount(t, [], home: const LoginScreen());
    expect(find.text('Выбрать профиль'), findsNothing);
    expect(find.text('Войти по QR-коду'), findsOneWidget);
  });

  for (final flow in [AuthState.awaitingSms, AuthState.awaiting2fa]) {
    testWidgets('No switching during $flow', (t) async {
      session
        ..signedIn = false
        ..flow = flow;
      await mount(t, [_a], home: const LoginScreen());
      expect(find.text('Выбрать профиль'), findsNothing);
      expect(find.text('Лена'), findsNothing);
    });
  }

  testWidgets('Storage failures are retryable and do not expose raw data', (
    t,
  ) async {
    await mount(t, [
      _a,
      const AccountSummary(id: 21, name: '+10000000000', phone: '+10000000000'),
    ], failOnce: true);
    expect(find.textContaining('private-storage-error'), findsNothing);
    await t.tap(find.byTooltip('Повторить'));
    await t.pumpAndSettle();
    expect(find.textContaining('10000000000'), findsNothing);
    expect(find.text('Профиль'), findsOneWidget);
    expect(find.textContaining('Код сверки'), findsOneWidget);
  });
}
