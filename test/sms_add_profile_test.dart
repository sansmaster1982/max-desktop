import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/core/sms_diagnostic.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/device_profile.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/repositories/auth_repository.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';

// No sockets or real account data. Hold the reply until after a second tap.
class _Wire implements MaxTransport {
  _Wire({
    this.confirmError = 'unknown-fixture-only',
    this.owner = 42,
    this.requirePassword = false,
  });

  final String confirmError;
  final int owner;
  final bool requirePassword;
  final _incoming = StreamController<Uint8List>();
  final requested = Completer<void>();
  final frames = <Uint8List>[];
  final ops = <int>[];

  @override
  Stream<Uint8List> get input => _incoming.stream;

  @override
  void add(Uint8List data) {
    final op = ByteData.sublistView(data).getUint16(4);
    ops.add(op);
    frames.add(Uint8List.fromList(data));
    switch (op) {
      case MaxOp.init:
        respond(1, {});
      case MaxOp.login:
        respond(1, {
          'profile': {
            'contact': {'id': owner},
          },
        });
      case MaxOp.authRequest:
        requested.complete();
      case MaxOp.authConfirm:
        if (requirePassword) {
          respond(1, {
            'passwordChallenge': {'trackId': 'offline-tracking'},
          });
        } else {
          respond(3, {'error': confirmError});
        }
      case MaxOp.twoFa:
        if (!requirePassword) throw StateError('Unexpected password challenge');
        respond(1, {
          'tokenAttrs': {
            'LOGIN': {'token': 'offline-second'},
          },
        });
      default:
        throw StateError('Unexpected operation in offline sign-in');
    }
  }

  void respond(int cmd, Map<String, Object?> payload) {
    final seq = ByteData.sublistView(frames.last).getUint16(2);
    _incoming.add(
      MaxCodec.frame(seq: seq, opcode: ops.last, payload: payload)..[1] = cmd,
    );
  }

  @override
  Future<void> flush() async {}

  @override
  void destroy() => unawaited(_incoming.close());
}

class _OfflineClient extends MaxClient {
  _OfflineClient(this.wire, SecureStorage store, {bool widgetTest = false})
    : super(
        deviceIdLoader: store.readOrCreateDeviceId,
        // Widget tests use a virtual clock and have no native device plugin.
        userAgentLoader:
            widgetTest
                ? (type) async => DeviceProfile.minimal(type)
                : DeviceProfile.userAgent,
      );
  final _Wire wire;
  int connections = 0;
  @override
  Future<MaxTransport> openSocket() async {
    connections++;
    return wire;
  }
}

Future<List<Uint8List>> _scenario(
  String? previous,
  int cmd,
  Map<String, Object?> reply,
  AuthIssue? expected,
) async {
  FlutterSecureStorage.setMockInitialValues({
    AppMeta.deviceIdKey: 'test-install',
  });
  final store = SecureStorage();
  Future<ProviderContainer> start(_OfflineClient client) async {
    final scope = ProviderContainer(
      overrides: [
        secureStorageProvider.overrideWithValue(store),
        maxClientProvider.overrideWithValue(client),
      ],
    );
    addTearDown(() async {
      scope.dispose();
      await client.close();
    });
    final ready = Completer<void>();
    final subscription = scope.listen(sessionProvider, (_, state) {
      if (state.status != SessionStatus.loading && !ready.isCompleted) {
        ready.complete();
      }
    }, fireImmediately: true);
    await ready.future.timeout(const Duration(seconds: 5));
    subscription.close();
    await Future<void>.delayed(Duration.zero);
    return scope;
  }

  if (previous != null) {
    await store.saveAccount(id: 42, kind: previous, token: 'local-fixture');
    final old = _OfflineClient(_Wire(), store);
    final first = await start(old);
    expect(first.read(sessionProvider).status, SessionStatus.signedIn);
    expect(await first.read(sessionProvider.notifier).addAccount(), isTrue);
    expect(first.read(sessionProvider).restartScope, isTrue);
    expect(old.isConnected, isFalse);
  }
  final wire = _Wire();
  final client = _OfflineClient(wire, store);
  final scope = await start(client);
  final controller = scope.read(sessionProvider.notifier);
  expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
  final attempt = controller.requestSms(
    previous == null ? '+10000000000' : '+1 (000) 000-00-00',
  );
  await wire.requested.future.timeout(const Duration(seconds: 3));
  await controller.requestSms('+10000000000');
  expect(scope.read(sessionProvider).requestIssue, isNull);
  wire.respond(cmd, reply);
  await attempt;
  final state = scope.read(sessionProvider);
  expect(state.requestIssue, expected);
  expect(
    state.smsDiagnostic != null,
    inspectSmsRefusals && expected == AuthIssue.requestRejected,
  );
  expect(
    state.authFlow,
    expected == null ? AuthState.awaitingSms : AuthState.unauthenticated,
  );
  expect(scope.read(authRepositoryProvider).hasSmsChallenge, expected == null);
  expect(client.isConnected, expected == null);
  if (expected != null) {
    await controller.resendSms();
    if (expected == AuthIssue.requestUpdate) {
      await controller.requestSms('+10000000000');
      expect(scope.read(sessionProvider).requestIssue, AuthIssue.requestUpdate);
    }
    controller.phoneEdited();
    expect(scope.read(sessionProvider).requestIssue, isNull);
    expect(scope.read(sessionProvider).smsDiagnostic, isNull);
  }
  expect(client.connections, 1);
  expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
  final init = MaxCodec.tryUnpack(wire.frames.first.sublist(10)) as Map;
  expect(init['userAgent'], DeviceProfile.minimal('WEB'));
  expect(await store.activeLogin(), isNull);
  expect(
    (await store.savedAccounts()).map((p) => p.id),
    previous == null ? <int>[] : [42],
  );
  await client.close();
  return wire.frames;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Add a second profile with a code and password, then restore both',
    (t) async {
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      final firstKind = ios ? 'ios' : 'android';
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = ios ? const Size(390, 844) : const Size(360, 800);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({
        AppMeta.deviceIdKey: 'test-install',
      });
      final store = SecureStorage();
      await store.saveAccount(id: 42, kind: firstKind, token: 'offline-first');
      await store.selectAccount(null, expected: 42);
      final wire = _Wire(owner: 43, requirePassword: true);
      final client = _OfflineClient(wire, store, widgetTest: true);
      final scope = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(store),
          maxClientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(() async {
        scope.dispose();
        await client.close();
      });
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await t.pumpAndSettle();
      Future<void> fill(String field, String value, String label) async {
        await t.enterText(find.byKey(ValueKey(field)), value);
        await t.pumpAndSettle();
        final button = find.text(label);
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button.hitTestable());
        if (field == 'phone') {
          // Release the held response before advancing past the request timeout.
          for (var i = 0; i < 20 && !wire.requested.isCompleted; i++) {
            await t.pump(const Duration(milliseconds: 50));
          }
          expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
          wire.respond(1, {'token': 'offline-request'});
        }
        await t.pumpAndSettle();
      }

      await fill('phone', '+10000000000', 'Получить код');
      // A delayed call can arrive after the resend countdown has elapsed.
      await t.pump(const Duration(seconds: 65));
      await t.pumpAndSettle();
      expect(scope.read(sessionProvider.notifier).smsWait.value, 0);
      expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
      await fill('smsCode', '001234', 'Подтвердить');
      expect(scope.read(sessionProvider).authFlow, AuthState.awaiting2fa);
      expect(await store.activeLogin(), isNull);
      await fill('password', 'local-test-only', 'Войти');
      expect(scope.read(sessionProvider).status, SessionStatus.signedIn);
      expect(client.connections, 1);
      expect(wire.ops, [
        MaxOp.init,
        MaxOp.authRequest,
        MaxOp.authConfirm,
        MaxOp.twoFa,
        MaxOp.login,
      ]);
      final init = MaxCodec.tryUnpack(wire.frames.first.sublist(10)) as Map;
      expect(init['userAgent']['deviceType'], 'WEB');
      expect((await store.activeLogin())?.owner, 43);
      expect((await store.activeLogin())?.kind, 'web');
      expect(
        (await store.savedAccounts()).map((a) => a.id),
        unorderedEquals([42, 43]),
      );
      await t.pumpWidget(const SizedBox.shrink());
      await client.close();
      for (final id in [43, 42]) {
        if (id == 42) await store.selectAccount(42, expected: 43);
        final restored = _Wire(owner: id);
        final next = _OfflineClient(restored, store, widgetTest: true);
        final repo = AuthRepository(client: next, storage: store);
        try {
          expect(await repo.tryRestoreSession(), isTrue);
          expect(next.myProfileId, id);
          expect(restored.ops, [MaxOp.init, MaxOp.login]);
          final init =
              MaxCodec.tryUnpack(restored.frames.first.sublist(10)) as Map;
          expect(
            init['userAgent']['deviceType'],
            id == 43 ? 'WEB' : firstKind.toUpperCase(),
          );
        } finally {
          await next.close();
        }
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
  // Exercise the real UI, repository and response parser together. The wire
  // cannot open a socket and the storage exists only for the duration of a test.
  for (final (name, command, reply, expected, setupRequired)
      in <(String, int, Map<String, Object?>, AuthIssue?, bool)>[
        (
          'version refusal',
          3,
          {'error': 'client.unsupported.version'},
          AuthIssue.requestUpdate,
          false,
        ),
        (
          'missing challenge with a wait',
          1,
          {'retryAfterSeconds': 20},
          AuthIssue.requestIncomplete,
          false,
        ),
        ('accepted', 1, {'token': 'offline-challenge'}, null, false),
        (
          'password setup required after code (SMS-13)',
          1,
          {'token': 'offline-challenge'},
          null,
          true,
        ),
      ]) {
    testWidgets(
      'Second account phone UI, single request: $name',
      (t) async {
        if (setupRequired) {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = switch (defaultTargetPlatform) {
            TargetPlatform.iOS => const Size(390, 844),
            TargetPlatform.android => const Size(360, 800),
            _ => const Size(1280, 800),
          };
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
        }
        FlutterSecureStorage.setMockInitialValues({
          AppMeta.deviceIdKey: 'fixture',
        });
        final store = SecureStorage();
        await store.saveAccount(id: 42, kind: 'web', token: 'local-fixture');
        await store.selectAccount(null, expected: 42);
        final wire =
            setupRequired
                ? _Wire(confirmError: 'password.setup.required')
                : _Wire();
        final client = _OfflineClient(wire, store, widgetTest: true);
        final scope = ProviderContainer(
          overrides: [
            secureStorageProvider.overrideWithValue(store),
            maxClientProvider.overrideWithValue(client),
          ],
        );
        addTearDown(() async {
          scope.dispose();
          await client.close();
        });
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: const MaterialApp(home: LoginScreen()),
          ),
        );
        await t.pumpAndSettle();
        final phone = find.byKey(const ValueKey('phone'));
        await t.enterText(phone, '8 (000) 000-00-00');
        final request = find.text('Получить код');
        await t.ensureVisible(request);
        await t.pumpAndSettle();
        expect(wire.ops, isEmpty);
        await t.tap(request);
        await t.tap(request);
        for (var tick = 0; tick < 20 && !wire.requested.isCompleted; tick++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(
          wire.ops,
          [MaxOp.init, MaxOp.authRequest],
          reason:
              'connections ${client.connections}, state ${scope.read(sessionProvider).status}, issue ${scope.read(sessionProvider).requestIssue}',
        );
        expect(find.byKey(const ValueKey('smsCode')), findsNothing);
        wire.respond(command, reply);
        await t.pumpAndSettle();
        final session = scope.read(sessionProvider);
        expect(session.requestIssue, expected);
        expect(
          find.byKey(const ValueKey('smsCode')),
          expected == null ? findsOneWidget : findsNothing,
        );
        if (expected == AuthIssue.requestUpdate) {
          expect(find.textContaining('SMS-12'), findsOneWidget);
          expect(find.byKey(const ValueKey('openQrLogin')), findsOneWidget);
          expect(request, findsNothing);
        } else if (expected == AuthIssue.requestIncomplete) {
          expect(
            scope.read(sessionProvider.notifier).smsWait.value,
            greaterThan(0),
          );
          expect(request, findsNothing);
        }
        await t.pump(const Duration(seconds: 65));
        await t.pumpAndSettle();
        expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
        final init = MaxCodec.tryUnpack(wire.frames.first.sublist(10)) as Map;
        expect(init['userAgent']['deviceType'], 'WEB');
        if (expected == null) {
          final field = find.byKey(const ValueKey('smsCode'));
          expect(find.byKey(const ValueKey('callCodeHelp')), findsOneWidget);
          expect(find.textContaining('MAX принял запрос.'), findsOneWidget);
          await t.enterText(field, '80000000000');
          final invalidSubmit = find.text('Подтвердить');
          await t.ensureVisible(invalidSubmit);
          await t.pumpAndSettle();
          await t.tap(invalidSubmit);
          await t.pumpAndSettle();
          expect(find.textContaining('Код длиннее 6 цифр'), findsOneWidget);
          expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
          await t.enterText(field, '001234');
          await t.pumpAndSettle();
          expect(wire.ops, [MaxOp.init, MaxOp.authRequest]);
          final submit = find.text('Подтвердить');
          await t.ensureVisible(submit);
          await t.pumpAndSettle();
          await t.tap(submit);
          await t.pumpAndSettle();
          final notice = find.text('MAX просит установить пароль для входа');
          final hint = find.byKey(const ValueKey('signInPasswordHint'));
          if (setupRequired) {
            final state = scope.read(sessionProvider);
            expect(state.requestIssue, AuthIssue.codeSetupRequired);
            expect(state.authFlow, AuthState.unauthenticated);
            expect(scope.read(authRepositoryProvider).hasSmsChallenge, isFalse);
            expect(notice.hitTestable(), findsOneWidget);
            expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
            expect(
              find.textContaining('«Безопасность» → «Пароль для входа»'),
              findsOneWidget,
            );
            expect(
              find
                  .text('Затем вернитесь в MAXIM и войдите снова.')
                  .hitTestable(),
              findsOneWidget,
            );
            expect(hint, findsNothing);
            expect(find.textContaining('(SMS-1)'), findsNothing);
            expect(find.text('Выбрать профиль'), findsOneWidget);
            final retry = find.widgetWithText(FilledButton, 'Получить код');
            expect(t.widget<FilledButton>(retry).onPressed, isNotNull);
          } else {
            expect(find.textContaining('(SMS-1)'), findsOneWidget);
            expect(hint, findsOneWidget);
            expect(
              find.textContaining('Если профиль уже открыт'),
              findsOneWidget,
            );
            expect(
              find.text('Сведения об отказе'),
              inspectSmsRefusals ? findsOneWidget : findsNothing,
            );
          }
          expect(find.textContaining('SMS-13'), findsNothing);
          expect(find.textContaining(wire.confirmError), findsNothing);
          expect(field, findsNothing);
          expect(phone, findsOneWidget);
          await t.pump(const Duration(seconds: 65));
          expect(wire.ops, [MaxOp.init, MaxOp.authRequest, MaxOp.authConfirm]);
          final sent = MaxCodec.tryUnpack(wire.frames.last.sublist(10)) as Map;
          expect(sent['verifyCode'], '001234');
          expect(sent['token'], 'offline-challenge');
          await t.enterText(phone, '8 (000) 000-00-01');
          await t.pumpAndSettle();
          expect(notice, findsNothing);
          expect(hint, findsNothing);
          expect(find.textContaining('(SMS-1)'), findsNothing);
          expect(wire.ops, [MaxOp.init, MaxOp.authRequest, MaxOp.authConfirm]);
        }
        expect(await store.activeLogin(), isNull);
        expect((await store.savedAccounts()).map((a) => a.id), [42]);
        await t.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  for (final (name, cmd, reply, expected) in [
    ('accepted', 1, {'token': 'offline-challenge'}, null),
    (
      'unrecognised refusal',
      3,
      {'error': 'unknown-fixture'},
      AuthIssue.requestRejected,
    ),
    (
      'password required',
      3,
      {'error': 'password.required'},
      AuthIssue.requestPassword,
    ),
    ('rate limit', 3, {'error': 429}, AuthIssue.rateLimited),
    (
      'unsupported client',
      3,
      {'error': 'client.unsupported.version'},
      AuthIssue.requestUpdate,
    ),
    ('missing challenge', 1, {'success': true}, AuthIssue.requestIncomplete),
  ]) {
    test(
      'First login and adding a profile have identical requests: $name',
      () async {
        final first = await _scenario(null, cmd, reply, expected);
        for (final kind in ['web', 'android', 'ios']) {
          final next = await _scenario(kind, cmd, reply, expected);
          for (var i = 0; i < first.length; i++) {
            expect(
              listEquals(first[i], next[i]),
              isTrue,
              reason: 'Frame $i changed after a $kind profile',
            );
          }
        }
      },
    );
  }
}
