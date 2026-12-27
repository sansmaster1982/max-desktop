import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';

/// No network. A mismatched server identity and an expired login must never
/// open the other account's database or discard its saved credentials.
class _Phone extends Fake implements MaxClient {
  String? kind;
  int? reported;
  Object? failure;
  int restores = 0;
  int closes = 0;
  int smsRequests = 0;
  AuthIssue? smsFailure;
  void Function()? revoked;
  @override
  set onAuthInvalid(void Function()? callback) => revoked = callback;
  @override
  int? myProfileId;
  @override
  String get profileName => myProfileId == 14 ? 'Марина' : 'Иван';
  @override
  String? get maskedPhone => null;
  @override
  Future<void> connect({String? deviceType}) async {
    kind = deviceType;
  }

  @override
  Future<SmsChallenge> startAuthSms(String phone) async {
    smsRequests++;
    final failure = smsFailure;
    if (failure != null) throw MaxAuthFailure(failure);
    return const SmsChallenge('offline-challenge');
  }

  @override
  Future<Uint8List> login(String token) async {
    restores++;
    if (failure != null) throw failure!;
    myProfileId = reported ?? {'one': 14, 'two': 145, 'three': 25}[token];
    return Uint8List(0);
  }

  @override
  Future<void> close() async {
    myProfileId = null;
    closes++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SecureStorage store;
  late _Phone phone;
  late ProviderContainer scope;
  late SessionController controller;
  Future<void> launch({Object? failure, int? reported}) async {
    phone =
        _Phone()
          ..failure = failure
          ..reported = reported;
    scope = ProviderContainer(
      overrides: [
        maxClientProvider.overrideWithValue(phone),
        secureStorageProvider.overrideWithValue(store),
      ],
    );
    addTearDown(scope.dispose);
    controller = scope.read(sessionProvider.notifier);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> pair() async {
    await store.saveAccount(
      id: 14,
      kind: 'ios',
      token: 'one',
      name: 'Марина',
      phone: '•••• 1100',
    );
    await store.selectAccount(null, expected: 14);
    await store.saveAccount(id: 145, kind: 'web', token: 'two', name: 'Иван');
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = SecureStorage();
  });

  test(
    'Upgrade preserves a verified legacy login and its installation',
    () async {
      await store.writeToken('one');
      await store.writeMyUserId(14);
      await store.writeTokenKind('android');
      final installation = await store.readOrCreateDeviceId();
      await launch();
      expect(phone.kind, 'ANDROID');
      expect(phone.myProfileId, 14);
      expect((await store.savedAccounts()).single.name, 'Марина');
      expect(await store.readOrCreateDeviceId(), installation);
      expect(
        await const FlutterSecureStorage().read(key: AppMeta.secureTokenKey),
        isNull,
      );
      expect(await SecureStorage().readToken(), 'one');
    },
  );

  for (final failure in [
    AuthIssue.requestRejected,
    AuthIssue.requestNoReason,
    AuthIssue.requestConflict,
    AuthIssue.requestPhone,
    AuthIssue.requestCheck,
    AuthIssue.requestUnreadable,
    AuthIssue.requestPassword,
    AuthIssue.requestUpdate,
    AuthIssue.rateLimited,
  ]) {
    test(
      'Second profile SMS failure preserves first login: $failure',
      () async {
        await store.saveAccount(id: 14, kind: 'web', token: 'one');
        await launch();
        expect(await controller.addAccount(), isTrue);
        await launch();
        phone.smsFailure = failure;
        await Future.wait([
          controller.requestSms('+10000000000'),
          controller.requestSms('+10000000000'),
        ]);
        final state = scope.read(sessionProvider);
        expect(state.status, SessionStatus.signedOut);
        expect(state.error, failure.description);
        expect(state.phone, isNull);
        expect(scope.read(authRepositoryProvider).hasSmsChallenge, isFalse);
        await controller.resendSms();
        expect(phone.smsRequests, 1);
        expect(phone.restores, 0);
        expect(await store.activeLogin(), isNull);
        expect((await store.savedAccounts()).single.id, 14);
        expect(await controller.switchAccount(14), isTrue);
        await launch();
        expect(phone.myProfileId, 14);
        expect(phone.kind, 'WEB');
      },
    );
  }

  test('Add, cancel, relaunch, add, switch to a different transport', () async {
    await store.saveAccount(id: 14, kind: 'ios', token: 'one');
    await launch();
    expect(phone.kind, 'IOS');
    expect(await controller.addAccount(), isTrue);
    expect(scope.read(sessionProvider).restartScope, isTrue);
    expect(phone.myProfileId, isNull);
    expect(await store.activeLogin(), isNull);
    await launch();
    expect(phone.restores, 0);
    expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
    expect(await controller.switchAccount(14), isTrue);
    await launch();
    expect(phone.myProfileId, 14);
    expect(await controller.addAccount(), isTrue);
    await launch();
    await controller.loginWithToken('two');
    expect(phone.myProfileId, 145);
    expect((await scope.read(savedAccountsProvider.future)).map((e) => e.id), [
      14,
      145,
    ]);
    expect(await controller.addAccount(), isFalse);
    expect(await controller.switchAccount(145), isFalse);
    expect(await controller.switchAccount(12345), isFalse);
    final first = controller.switchAccount(14);
    expect(await controller.switchAccount(14), isFalse);
    expect(await first, isTrue);
    expect(phone.myProfileId, isNull);
    await launch();
    expect(phone.kind, 'IOS');
    expect(phone.myProfileId, 14);
    expect(phone.restores, 1);
    expect(await controller.switchAccount(145), isTrue);
    await launch();
    expect(phone.kind, 'WEB');
    expect(phone.myProfileId, 145);
    expect(phone.restores, 1);
  });

  test(
    'Owner-specific logout clears only exact DM password prefixes',
    () async {
      await pair();
      const mine = 'maxim_dm_v1_14_peer_18', other = 'maxim_dm_v1_145_peer_18';
      await store.writeDarkPassword(mine, 'first');
      await store.writeDarkPassword(other, 'second');
      await store.selectAccount(14, expected: 145);
      await launch();
      await controller.logout();
      expect(await store.activeLogin(), isNull);
      expect(await store.readDarkPassword(mine), isNull);
      expect(await store.readDarkPassword(other), 'second');
      expect((await store.savedAccounts()).single.id, 145);
      await launch();
      expect(phone.restores, 0);
      expect(await controller.switchAccount(145), isTrue);
      await launch();
      expect(phone.myProfileId, 145);
    },
  );

  test(
    'Explicit retention is limited to one sign-out and one profile',
    () async {
      await pair();
      const mine = 'maxim_dm_v1_145_peer_18';
      const other = 'maxim_dm_v1_14_peer_18';
      await store.writeDarkPassword(mine, 'saved');
      await store.writeDarkPassword(other, 'other');
      await launch();
      await controller.logout(keepDarkPasswordsFor: 14);
      expect(phone.closes, 0);
      expect(await store.readMyUserId(), 145);
      await expectLater(store.wipe(keepDarkPasswordsFor: 14), throwsStateError);
      expect(await store.readMyUserId(), 145);
      await controller.logout(keepDarkPasswordsFor: 145);
      expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
      expect(await store.activeLogin(), isNull);
      expect(await store.readToken(), isNull);
      expect((await store.savedAccounts()).single.id, 14);
      expect(await store.readDarkPassword(mine), 'saved');
      expect(await store.readDarkPassword(other), 'other');
      await launch();
      expect(phone.restores, 0);
      await controller.loginWithToken('two');
      expect(phone.myProfileId, 145);
      expect(await store.readDarkPassword(mine), 'saved');
      await controller.logout();
      expect(await store.readDarkPassword(mine), isNull);
      expect(await store.readDarkPassword(other), 'other');
    },
  );

  test('A revoked session does not opt in to password retention', () async {
    await pair();
    const mine = 'maxim_dm_v1_145_peer_18';
    await store.writeDarkPassword(mine, 'saved');
    await launch();
    phone.revoked!();
    await Future<void>.delayed(Duration.zero);
    expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
    expect(await store.readDarkPassword(mine), isNull);
    expect(await store.readToken(), isNull);
  });

  test(
    'Network failure allows returning to the other account and retry',
    () async {
      await pair();
      await launch(failure: const MaxTimeout('test'));
      expect(scope.read(sessionProvider).canRetryRestore, isTrue);
      expect(await store.savedAccounts(), hasLength(2));
      expect(await controller.switchAccount(14), isTrue);
      await launch();
      expect(phone.myProfileId, 14);
      expect(await controller.switchAccount(145), isTrue);
      await launch();
      expect(phone.myProfileId, 145);
    },
  );

  for (final mismatch in [true, false]) {
    test(
      'Revoked session or mismatched owner only forgets target, mismatch=$mismatch',
      () async {
        await pair();
        await launch(
          failure: mismatch ? null : const InvalidSession(),
          reported: mismatch ? 14 : null,
        );
        expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
        expect(phone.myProfileId, isNull);
        expect(await store.activeLogin(), isNull);
        expect((await store.savedAccounts()).single.id, 14);
        expect(await controller.switchAccount(14), isTrue);
        await launch();
        expect(phone.myProfileId, 14);
      },
    );
  }

  test(
    'Duplicate login remains one slot, owner summary never includes a raw phone',
    () async {
      await store.saveAccount(
        id: 14,
        kind: 'web',
        token: 'one',
        name: '+1 555 000 1111',
        phone: '+1 555 000 1111',
      );
      await store.selectAccount(null, expected: 14);
      await store.saveAccount(id: 14, kind: 'android', token: 'one');
      final account = (await store.savedAccounts()).single;
      expect(account.name, isEmpty);
      expect(account.phone, isEmpty);
      expect(await store.readTokenKind(), 'android');
      await store.renameActiveAccount(14, 'Новое имя');
      expect((await store.savedAccounts()).single.name, 'Новое имя');
    },
  );

  test(
    'Stale selection, delayed rename or third account cannot overwrite either slot',
    () async {
      await pair();
      await expectLater(
        store.selectAccount(14, expected: 14),
        throwsStateError,
      );
      await expectLater(
        store.selectAccount(null, expected: 145),
        throwsStateError,
      );
      await expectLater(
        store.saveAccount(id: 25, kind: 'web', token: 'three'),
        throwsA(isA<AccountLimitReached>()),
      );
      await store.renameActiveAccount(14, 'Чужое имя');
      expect((await store.savedAccounts()).map((a) => a.name), [
        'Марина',
        'Иван',
      ]);
      expect(await store.readToken(), 'two');
      await store.selectAccount(14, expected: 145);
      expect(await store.readToken(), 'one');
    },
  );

  test(
    'Corrupt record blocks restore, never falls back to stale legacy data',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        AppMeta.secureTokenKey: 'one',
        'maxim_accounts_v1': '{broken-test-data',
      });
      await launch();
      expect(phone.restores, 0);
      expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
      expect(
        scope.read(sessionProvider).error,
        isNot(contains('broken-test-data')),
      );
      await expectLater(store.savedAccounts(), throwsFormatException);
    },
  );
}
