import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/app.dart';
import 'package:maxim_messenger/core/device_auth.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/device_protection.dart';

class _Auth implements DeviceAuth {
  final prompts = <String>[];
  DeviceAuthResult result = DeviceAuthResult.verified;
  Completer<DeviceAuthResult>? pending;

  @override
  Future<DeviceAuthResult> verify(String reason) async {
    prompts.add(reason);
    return pending == null ? result : await pending!.future;
  }
}

class _Storage extends SecureStorage {
  String? value;
  bool failWrite = false;
  bool failRead = false;

  @override
  Future<String?> readDeviceProtection() async {
    if (failRead) throw StateError('locked');
    return value;
  }

  @override
  Future<void> writeDeviceProtection(String data) async {
    if (failWrite) throw StateError('locked');
    value = data;
  }
}

void main() {
  late _Storage store;
  late _Auth auth;
  Future<DeviceProtection> newPolicy() async {
    final policy = DeviceProtection(storage: store, auth: auth);
    addTearDown(policy.dispose);
    await policy.load();
    return policy;
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = _Storage();
    auth = _Auth();
  });

  test('No opt-ins on a fresh install, no prompt for existing chat', () async {
    final p = await newPolicy();
    expect(p.ready, isTrue);
    expect(p.obscured || p.appLock || p.confirmResume, isFalse);
    expect(p.overrideFor('one'), isNull);
    expect(await p.authorizeResume('one'), isTrue);
    expect(auth.prompts, isEmpty);
    expect(store.value, isNull);
  });

  test(
    'Account-specific exceptions survive restart and never authorize another chat',
    () async {
      final p = await newPolicy();
      const direct = 'owner_a_peer_42';
      const other = 'owner_b_peer_42';
      expect(await p.setConfirmResume(true), isTrue);
      expect(await p.setOverride(direct, false), isTrue);
      expect(await p.setAppLock(true), isTrue);
      expect(store.value, isNot(contains('owner_a')));
      final next = await newPolicy();
      expect(next.locked, isTrue);
      auth.prompts.clear();
      expect(await next.authorizeResume(direct), isFalse);
      expect(await next.setAppLock(false), isFalse);
      expect(auth.prompts, isEmpty);
      expect(await next.unlock(), isTrue);
      expect(await next.authorizeResume(direct), isTrue);
      expect(auth.prompts, hasLength(1));
      expect(await next.authorizeResume(other), isTrue);
      expect(await next.authorizeResume(other), isTrue);
      expect(auth.prompts, hasLength(3));
      auth.result = DeviceAuthResult.canceled;
      expect(await next.setOverride(other, false), isFalse);
      expect(await next.setConfirmResume(false), isFalse);
      expect(await next.setAppLock(false), isFalse);
      expect(await next.setTimeoutSeconds(60), isFalse);
      expect(
        next.appLock && next.confirmResume && next.requiresResume(other),
        isTrue,
      );
      expect(next.timeoutSeconds, 0);
      auth.result = DeviceAuthResult.verified;
      expect(await next.setOverride(direct, null), isTrue);
      expect(await next.authorizeResume(direct), isTrue);
      expect(next.requiresResume(direct), isTrue);
    },
  );

  test(
    'Unreadable policy blocks the session until a successful retry',
    () async {
      store.failRead = true;
      final p = await newPolicy();
      expect(p.failed && p.obscured, isTrue);
      expect(await p.authorizeResume('chat'), isFalse);
      expect(await p.unlock(), isFalse);
      store.failRead = false;
      store.value =
          '{"app":false,"seconds":0,"resume":false,"chats":{"broken":true}}';
      await p.load();
      expect(p.failed && p.locked, isTrue);
      store.value = null;
      await p.load();
      expect(p.ready && !p.failed && !p.locked, isTrue);
      expect(auth.prompts, isEmpty);
    },
  );

  test(
    'A failed save or unavailable PIN leaves the previous rule intact',
    () async {
      final p = await newPolicy();
      expect(await p.setOverride('chat', true), isTrue);
      store.failWrite = true;
      expect(await p.setOverride('chat', false), isFalse);
      expect(p.error, isNotNull);
      expect(p.requiresResume('chat'), isTrue);
      auth.result = DeviceAuthResult.unavailable;
      expect(await p.authorizeResume('chat'), isFalse);
      expect(p.error, isNotNull);
      expect(await p.setAppLock(true), isFalse);
      expect(p.appLock, isFalse);
      expect((await newPolicy()).requiresResume('chat'), isTrue);
    },
  );

  test(
    'An in-flight prompt cannot change two settings or outlive its scope',
    () async {
      final p = DeviceProtection(storage: store, auth: auth);
      await p.load();
      auth.pending = Completer();
      final first = p.setConfirmResume(true);
      expect(await p.setAppLock(true), isFalse);
      expect(await p.authorizeResume('chat'), isFalse);
      expect(auth.prompts, hasLength(1));
      p.dispose();
      auth.pending!.complete(DeviceAuthResult.verified);
      expect(await first, isFalse);
      expect(store.value, isNull);
    },
  );

  testWidgets(
    'Returning and canceling a chat prompt cannot dismiss the app lock',
    (tester) async {
      final p = await newPolicy();
      await p.setAppLock(true);
      await p.setConfirmResume(true);
      auth.pending = Completer();
      final resume = p.authorizeResume('chat');
      p.lifecycle(AppLifecycleState.hidden);
      p.lifecycle(AppLifecycleState.resumed);
      expect(p.obscured, isTrue);
      auth.pending!.complete(DeviceAuthResult.canceled);
      expect(await resume, isFalse);
      expect(p.locked, isTrue);
      auth.pending = null;
      expect(await p.unlock(), isTrue);
      expect(p.obscured, isFalse);
    },
  );

  testWidgets('An Android credential activity may finish before resumed', (
    tester,
  ) async {
    final p = await newPolicy();
    await p.setAppLock(true);
    await p.setConfirmResume(true);
    auth.pending = Completer();
    final resume = p.authorizeResume('chat');
    p.lifecycle(AppLifecycleState.inactive);
    p.lifecycle(AppLifecycleState.hidden);
    p.lifecycle(AppLifecycleState.paused);
    expect(p.obscured, isTrue);
    auth.pending!.complete(DeviceAuthResult.verified);
    await tester.pump();
    expect(p.busy, isTrue);
    p.lifecycle(AppLifecycleState.resumed);
    expect(await resume, isTrue);
    expect(p.obscured, isFalse);
    expect(auth.prompts, hasLength(3));
  });

  testWidgets(
    'Timeout counts from the first hidden event and cancels on early return',
    (tester) async {
      final p = await newPolicy();
      await p.setAppLock(true);
      await p.setTimeoutSeconds(60);
      p.lifecycle(AppLifecycleState.inactive);
      expect(p.locked, isFalse);
      p.lifecycle(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 59));
      expect(p.obscured && !p.locked, isTrue);
      p.lifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 70));
      expect(p.obscured, isFalse);
      p.lifecycle(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 10));
      p.lifecycle(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 50));
      expect(p.locked, isTrue);
      expect(await p.unlock(), isFalse);
      p.lifecycle(AppLifecycleState.resumed);
      expect(p.locked, isTrue);
      expect(await p.unlock(), isTrue);
      expect(p.locked, isFalse);
    },
  );

  testWidgets(
    'App lock precedes session startup and covers the top route without losing it',
    (tester) async {
      final p = await newPolicy();
      await p.setAppLock(true);
      auth.prompts.clear();
      auth.result = DeviceAuthResult.canceled;
      var built = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceAuthProvider.overrideWithValue(auth),
            deviceProtectionProvider.overrideWith(
              (ref) => DeviceProtection(
                storage: store,
                auth: ref.read(deviceAuthProvider),
              )..load(),
            ),
          ],
          child: MaximView(
            protectSession: true,
            home: Builder(
              builder: (context) {
                built = true;
                return Scaffold(
                  body: TextButton(
                    onPressed:
                        () => showDialog<void>(
                          context: context,
                          builder:
                              (_) =>
                                  const AlertDialog(content: Text('private')),
                        ),
                    child: const Text('open'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(built, isFalse);
      expect(auth.prompts, hasLength(1));
      final unlock = find.text(uiText('Разблокировать MAXIM'));
      expect(unlock, findsOneWidget);
      auth.result = DeviceAuthResult.verified;
      await tester.tap(unlock);
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('private'), findsOneWidget);
      auth.result = DeviceAuthResult.canceled;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(find.text('private'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(auth.prompts, hasLength(3));
      expect(find.text('private'), findsNothing);
      expect(unlock, findsOneWidget);
      auth.result = DeviceAuthResult.verified;
      await tester.tap(unlock);
      await tester.pumpAndSettle();
      expect(find.text('private'), findsOneWidget);
      expect(auth.prompts, hasLength(4));
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );
}
