import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/qr_auth.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';
import 'package:qr_flutter/qr_flutter.dart';

class _Client extends Fake implements MaxClient {
  int requests = 0;
  int phoneRequests = 0;

  @override
  Future<SmsChallenge> startAuthSms(String phone) async {
    phoneRequests++;
    throw const MaxAuthFailure(AuthIssue.requestUpdate);
  }

  final polls = <String>[];
  final finishes = <String>[];
  bool approved = false;
  bool expired = false;
  bool needsPassword = false;
  int loginProfile = 42;
  Completer<QrStatus>? pendingPoll;
  Completer<QrResult>? pendingFinish;
  (String, String)? submitted;
  (String, int)? loginArgs;

  @override
  bool isConnected = false;

  @override
  int? myProfileId;

  @override
  String? get profileName => null;
  @override
  String? get maskedPhone => null;

  @override
  set onAuthInvalid(void Function()? value) {}

  @override
  Future<void> connect({String? deviceType}) async {
    isConnected = true;
  }

  @override
  Future<void> connectQr() => connect(deviceType: 'WEB');

  @override
  Future<void> close() async {
    isConnected = false;
    myProfileId = null;
  }

  @override
  Future<QrChallenge> createQr() async {
    requests++;
    return QrChallenge(
      link: 'https://example.invalid/scan/$requests',
      trackId: 'qr-$requests',
      ttl: const Duration(seconds: 30),
      interval: const Duration(seconds: 1),
    );
  }

  @override
  Future<QrStatus> pollQr(String trackId) async {
    polls.add(trackId);
    if (pendingPoll != null) return pendingPoll!.future;
    return QrStatus(
      available: approved,
      ttl: expired ? Duration.zero : const Duration(seconds: 20),
    );
  }

  @override
  Future<QrResult> finishQr(String trackId) async {
    finishes.add(trackId);
    if (pendingFinish != null) return pendingFinish!.future;
    return needsPassword
        ? QrResult(passwordTrack: 'second-factor')
        : QrResult(token: 'sample', profileId: 42);
  }

  @override
  Future<QrResult> confirmQrPassword(String trackId, String password) async {
    submitted = (trackId, password);
    return QrResult(token: 'sample', profileId: 42);
  }

  @override
  Future<Uint8List> loginQr(String token, int expectedProfile) async {
    loginArgs = (token, expectedProfile);
    myProfileId = loginProfile;
    return Uint8List(0);
  }
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  final qr = find.byType(QrImageView);
  final phone = find.byKey(const ValueKey('phone'));
  final cancel = find.byKey(const ValueKey('cancelQrLogin'));
  final refresh = find.byKey(const ValueKey('refreshQrLogin'));
  late _Client client;
  late SecureStorage storage;
  late ProviderContainer scope;

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pump();
    await t.tap(target);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  Future<void> openQr(
    WidgetTester t, {
    bool afterVersionError = false,
    String? savedMobile,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    client = _Client();
    storage = SecureStorage();
    if (afterVersionError) {
      await storage.saveAccount(id: 14, kind: 'web', token: 'offline-first');
      await storage.selectAccount(null, expected: 14);
    }
    if (savedMobile != null) {
      await storage.saveAccount(
        id: 42,
        kind: savedMobile,
        token: 'first-mobile',
      );
      await storage.selectAccount(null, expected: 42);
    }
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(client),
          secureStorageProvider.overrideWithValue(storage),
          sessionProvider.overrideWith(
            () => SessionController(
              initial: const SessionState(status: SessionStatus.signedOut),
            ),
          ),
        ],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await t.pumpAndSettle();
    scope = ProviderScope.containerOf(t.element(find.byType(LoginScreen)));
    expect(phone, findsOneWidget);
    expect(qr, findsNothing);
    expect(client.requests, 0);
    if (afterVersionError) {
      await t.enterText(phone, '+10000000000');
      await tap(t, find.text('Получить код'));
      await t.pumpAndSettle();
      expect(client.phoneRequests, 1);
      expect(client.requests, 0);
      expect(client.isConnected, isFalse);
      expect(find.text(AuthIssue.requestUpdate.description), findsOneWidget);
      expect((await storage.savedAccounts()).single.id, 14);
    }
    await tap(t, find.byKey(const ValueKey('openQrLogin')));
    expect(client.requests, 1);
    expect(phone, findsNothing);
    expect(qr, findsOneWidget);
    expect(
      find.descendant(of: qr, matching: find.byType(CustomPaint)),
      findsOneWidget,
    );
    expect(
      scope.read(sessionProvider).qrLink,
      'https://example.invalid/scan/1',
    );
    expect(find.textContaining('example.invalid'), findsNothing);
  }

  Future<void> expectSignedOut() async {
    expect(qr, findsNothing);
    expect(scope.read(sessionProvider).qrLink, isNull);
    expect(scope.read(sessionProvider).status, SessionStatus.signedOut);
    expect(client.isConnected, isFalse);
    expect(await storage.readToken(), isNull);
    expect(await storage.readTokenKind(), isNull);
    expect(await storage.readMyUserId(), isNull);
  }

  Future<Completer<QrStatus>> holdPoll(WidgetTester t) async {
    final poll = client.pendingPoll = Completer<QrStatus>();
    await t.pump(const Duration(seconds: 2));
    expect(client.polls, ['qr-1']);
    return poll;
  }

  testWidgets(
    'After a version refusal QR requires a tap and preserves the first profile',
    (t) async {
      await openQr(t, afterVersionError: true);
      expect(client.loginArgs, isNull);
      expect(await storage.activeLogin(), isNull);
      client.approved = true;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(scope.read(sessionProvider).status, SessionStatus.signedIn);
      expect(
        (await storage.savedAccounts()).map((p) => p.id),
        unorderedEquals([14, 42]),
      );
      expect(await storage.readMyUserId(), 42);
      expect(client.phoneRequests, 1);
      expect(client.requests, 1);
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets(
    'Adding the same profile via QR keeps its mobile login intact',
    (t) async {
      final kind =
          defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
      await openQr(t, savedMobile: kind);
      client.approved = true;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(scope.read(sessionProvider).qrPhase, QrPhase.failed);
      expect(find.textContaining('Этот профиль уже есть'), findsOneWidget);
      expect(client.isConnected, isFalse);
      expect(client.phoneRequests, 0);
      expect(client.requests, 1);
      expect(await storage.activeLogin(), isNull);
      expect((await storage.savedAccounts()).single.id, 42);
      await tap(t, cancel);
      await storage.selectAccount(42, expected: null);
      expect(await storage.readTokenKind(), kind);
      expect(await storage.readToken(), 'first-mobile');
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets(
    'Rotating a small phone keeps the pending QR and cancel stops polling',
    (t) async {
      await openQr(t);
      t.view.physicalSize = const Size(568, 320);
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(t.takeException(), isNull);
      expect(client.requests, 1);
      expect(client.polls, contains('qr-1'));
      expect(client.finishes, isEmpty);
      expect(qr, findsOneWidget);
      await t.ensureVisible(qr);
      await t.pump();
      final bounds = t.getRect(qr);
      expect(bounds.top, greaterThanOrEqualTo(-0.5));
      expect(bounds.bottom, lessThanOrEqualTo(320.5));
      await tap(t, cancel);
      expect(qr, findsNothing);
      expect(phone, findsOneWidget);
      expect(scope.read(sessionProvider).qrLink, isNull);
      final polls = client.polls.length;
      client.approved = true;
      await t.pump(const Duration(seconds: 35));
      expect(client.polls, hasLength(polls));
      expect(client.finishes, isEmpty);
      expect(await storage.readToken(), isNull);
    },
    variant: mobile,
  );

  testWidgets(
    'An expired QR is hidden until an explicit refresh starts a new track',
    (t) async {
      await openQr(t);
      client.expired = true;
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(qr, findsNothing);
      expect(scope.read(sessionProvider).qrLink, isNull);
      expect(client.requests, 1);
      client.expired = false;
      await tap(t, refresh);
      expect(qr, findsOneWidget);
      expect(
        scope.read(sessionProvider).qrLink,
        'https://example.invalid/scan/2',
      );
      await t.pump(const Duration(seconds: 2));
      expect(client.polls.last, 'qr-2');
      await tap(t, cancel);
    },
    variant: mobile,
  );

  testWidgets('Cancelling during confirmation discards a late token', (
    t,
  ) async {
    await openQr(t);
    client.approved = true;
    final finish = client.pendingFinish = Completer<QrResult>();
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(client.finishes, ['qr-1']);
    expect(scope.read(sessionProvider).qrPhase, QrPhase.verifying);
    await tap(t, cancel);
    expect(client.isConnected, isFalse);
    finish.complete(const QrResult(token: 'late', profileId: 42));
    await t.pumpAndSettle();
    expect(client.loginArgs, isNull);
    expect(phone, findsOneWidget);
    await expectSignedOut();
  }, variant: mobile);

  testWidgets(
    'Going inactive while waiting hides the QR and ignores a late approval',
    (t) async {
      final lifecycle = t.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      await openQr(t);
      final poll = await holdPoll(t);
      lifecycle(AppLifecycleState.inactive);
      try {
        await t.pump();
        expect(qr, findsNothing);
        expect(client.isConnected, isFalse);
      } finally {
        lifecycle(AppLifecycleState.resumed);
      }
      poll.complete(const QrStatus(available: true, ttl: Duration.zero));
      await t.pumpAndSettle();
      expect(client.finishes, isEmpty);
      expect(client.requests, 1);
      expect(phone, findsOneWidget);
      await expectSignedOut();
    },
    variant: mobile,
  );

  testWidgets(
    'A mismatched login profile cannot persist the approved credentials',
    (t) async {
      await openQr(t);
      client.approved = true;
      client.loginProfile = 77;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(client.loginArgs, ('sample', 42));
      expect(refresh, findsOneWidget);
      await expectSignedOut();
    },
    variant: mobile,
  );

  testWidgets(
    'The local deadline hides the QR before a slow poll returns approval',
    (t) async {
      await openQr(t);
      final poll = await holdPoll(t);
      await t.pump(const Duration(seconds: 29));
      await t.pump();
      expect(client.isConnected, isFalse);
      expect(qr, findsNothing);
      expect(scope.read(sessionProvider).qrLink, isNull);
      poll.complete(const QrStatus(available: true, ttl: Duration.zero));
      await t.pumpAndSettle();
      expect(client.finishes, isEmpty);
      expect(refresh, findsOneWidget);
      expect(client.requests, 1);
      await expectSignedOut();
    },
    variant: mobile,
  );

  testWidgets(
    'Server rejection offers retry without exposing private details',
    (t) async {
      await openQr(t);
      final poll = await holdPoll(t);
      poll.completeError(
        const MaxRejected('private-detail', 3, reason: 'private-reason'),
      );
      await t.pumpAndSettle();
      final error = scope.read(sessionProvider).error;
      expect(error, isNotEmpty);
      expect(error, isNot(contains('private-')));
      expect(find.text(error!), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      expect(refresh, findsOneWidget);
      expect(client.finishes, isEmpty);
      await expectSignedOut();
    },
    variant: mobile,
  );

  for (final twoFactor in [false, true]) {
    testWidgets(
      'Approved QR signs in with the confirmed profile, 2FA=$twoFactor',
      (t) async {
        await openQr(t);
        client.needsPassword = twoFactor;
        client.approved = true;
        await t.pump(const Duration(seconds: 2));
        await t.pumpAndSettle();
        expect(client.finishes, ['qr-1']);
        expect(qr, findsNothing);
        if (twoFactor) {
          expect(client.loginArgs, isNull);
          expect(await storage.readToken(), isNull);
          final field = find.byKey(const ValueKey('password'));
          expect(t.widget<TextField>(field).obscureText, isTrue);
          await t.enterText(field, '  test password  ');
          await tap(t, find.text('Войти'));
          expect(client.submitted, ('second-factor', '  test password  '));
        }
        expect(client.loginArgs, ('sample', 42));
        expect(scope.read(sessionProvider).status, SessionStatus.signedIn);
        expect(await storage.readToken(), 'sample');
        expect(await storage.readMyUserId(), 42);
        expect(t.takeException(), isNull);
      },
      variant: mobile,
    );
  }
}
