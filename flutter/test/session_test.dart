import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/core/sms_diagnostic.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/repositories/auth_repository.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';

/// No transport. Any unexpected method fails locally instead of opening a socket.
class _Client extends Fake implements MaxClient {
  int? profile = 42;
  Object? failure;
  Object? connectFailure;
  Object? smsFailure;
  Duration? resendWait;
  Object? codeFailure;
  Object? passwordFailure;
  bool needsPassword = true;
  int connections = 0;
  int smsRequests = 0;
  int codeAttempts = 0;
  String? lastPhone;
  String? lastCode;
  String? lastDeviceType;
  void Function()? invalidated;
  int loginAttempts = 0;

  @override
  bool isConnected = false;

  @override
  int? myProfileId;

  @override
  String? profileName;
  @override
  String? maskedPhone;

  @override
  set onAuthInvalid(void Function()? value) => invalidated = value;

  @override
  Future<void> connect({String? deviceType}) async {
    lastDeviceType = deviceType;
    if (connectFailure != null) throw connectFailure!;
    connections++;
    isConnected = true;
  }

  @override
  Future<Uint8List> login(String token) async {
    loginAttempts++;
    if (failure != null) throw failure!;
    myProfileId = profile;
    return Uint8List(0);
  }

  @override
  Future<SmsChallenge> startAuthSms(String phone) async {
    smsRequests++;
    lastPhone = phone;
    if (smsFailure != null) throw smsFailure!;
    return SmsChallenge('challenge-$smsRequests', retryIn: resendWait);
  }

  @override
  Future<({String? authToken, String? trackId})> confirmSms(
    String verifyToken,
    String code,
  ) async {
    codeAttempts++;
    lastCode = code;
    if (codeFailure != null) throw codeFailure!;
    return needsPassword
        ? (authToken: null, trackId: 'second-factor')
        : (authToken: 'accepted', trackId: null);
  }

  @override
  Future<String> confirm2fa(String trackId, String password) async {
    if (passwordFailure != null) throw passwordFailure!;
    return 'accepted';
  }

  @override
  Future<void> close() async {
    isConnected = false;
    myProfileId = null;
  }
}

class _DelayedStorage extends SecureStorage {
  final writing = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> saveAccount({
    required int id,
    required String kind,
    required String token,
    String? name,
    String? phone,
  }) async {
    if (!writing.isCompleted) {
      writing.complete();
      await resume.future;
    }
    await super.saveAccount(
      id: id,
      kind: kind,
      token: token,
      name: name,
      phone: phone,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Client client;
  late SecureStorage storage;
  late AuthRepository repo;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    client = _Client();
    storage = SecureStorage();
    repo = AuthRepository(client: client, storage: storage);
  });

  test(
    'Desktop number login retains a web session without an Android fallback',
    () async {
      final desktop = AuthRepository(
        client: client,
        storage: storage,
        desktop: true,
      );
      client.needsPassword = false;
      await desktop.requestSms('synthetic');
      expect(client.lastDeviceType, 'WEB');
      expect(client.smsRequests, 1);
      await desktop.submitSmsCode('dummy');
      expect((await storage.activeLogin())?.kind, 'web');
      await desktop.resetLogin();
      expect(await desktop.tryRestoreSession(), isTrue);
      expect(client.lastDeviceType, 'WEB');
      expect(client.smsRequests, 1);
    },
  );

  for (final needsPassword in [false, true]) {
    test(
      'Mobile number login stays web on reconnect, 2FA=$needsPassword',
      () async {
        client.needsPassword = needsPassword;
        await repo.requestSms('synthetic');
        expect(client.lastDeviceType, 'WEB');
        client.isConnected = false;
        final next = await repo.submitSmsCode('dummy');
        expect(client.lastDeviceType, 'WEB');
        if (needsPassword) {
          expect(next, AuthState.awaiting2fa);
          client.isConnected = false;
          await repo.submit2fa('fixture');
          expect(client.lastDeviceType, 'WEB');
        } else {
          expect(next, AuthState.authenticated);
        }
        expect(client.connections, needsPassword ? 3 : 2);
        expect((await storage.activeLogin())?.kind, 'web');
        await repo.resetLogin();
        expect(await repo.tryRestoreSession(), isTrue);
        expect(client.lastDeviceType, 'WEB');
        expect(client.smsRequests, 1);
        expect(client.codeAttempts, 1);
      },
    );
  }

  Future<void> showLogin(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(repo)],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'English phone sign-in on a clean device asks for a code before 2FA',
    (t) async {
      final previousLanguage = uiLanguage;
      addTearDown(() => setUiLanguage(previousLanguage));
      setUiLanguage('en');
      // Create the serialized storage write queue in the widget's fake clock.
      storage = SecureStorage();
      repo = AuthRepository(client: client, storage: storage);
      await showLogin(t);
      Future<void> press(String label) async {
        final target = find.text(label);
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
      }

      expect(find.text('By phone'), findsOneWidget);
      expect(await storage.activeLogin(), isNull);
      await t.enterText(find.byKey(const ValueKey('phone')), '+12025550142');
      await press('Get code');
      expect(client.lastPhone, '+12025550142');
      expect(client.smsRequests, 1);
      expect(find.text('Code'), findsOneWidget);
      expect(find.byKey(const ValueKey('password')), findsNothing);
      expect(client.loginAttempts, 0);

      await t.enterText(find.byKey(const ValueKey('smsCode')), '001234');
      await press('Confirm');
      expect(client.lastCode, '001234');
      expect(find.text('2FA password'), findsOneWidget);
      expect(await storage.activeLogin(), isNull);
      await t.enterText(find.byKey(const ValueKey('password')), 'fixture');
      await press('Sign in');
      expect(client.loginAttempts, 1);
      expect((await storage.activeLogin())?.kind, 'web');
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Practice profile works from English help without authenticating or touching saved accounts',
    (t) async {
      final previousLanguage = uiLanguage;
      addTearDown(() => setUiLanguage(previousLanguage));
      setUiLanguage('en');
      await showLogin(t);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      Finder field(String key) => find.byKey(ValueKey(key));
      Future<void> press(Finder target) async {
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      expect(find.text('Open practice profile'), findsNothing);
      await press(find.text('How to use MAXIM'));
      await press(find.text('Open practice profile'));
      expect(find.text('Practice profile'), findsOneWidget);
      if (defaultTargetPlatform == TargetPlatform.android) {
        await press(field('demoCall'));
        expect(field('demoCallScreen'), findsOneWidget);
        expect(find.text('Test microphone'), findsOneWidget);
        expect(find.text('Test camera'), findsOneWidget);
        await t.pageBack();
        await t.pumpAndSettle();
      } else {
        expect(field('demoCall'), findsNothing);
      }
      await press(field('demoSettings'));
      await press(field('demoHidePreviews'));
      await press(field('demoSendOnEnter'));
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('Message hidden'), findsWidgets);
      await t.enterText(field('demoSearch'), 'thermos');
      await t.pumpAndSettle();
      expect(field('demoChat-1'), findsNothing);
      await t.enterText(field('demoSearch'), '');
      await t.pumpAndSettle();
      await press(field('demoUnread'));
      expect(field('demoChat-3'), findsNothing);
      await press(field('demoContacts'));
      expect(field('demoChat-1'), findsNothing);
      await press(field('demoChats'));
      await t.enterText(field('demoSearch'), 'Family');
      await t.pumpAndSettle();
      expect(field('demoChat-2'), findsNothing);
      await press(field('demoChat-1'));
      expect(
        t.widget<TextField>(field('demoComposer')).textInputAction,
        TextInputAction.newline,
      );
      await t.enterText(field('demoComposer'), 'Practice only');
      await t.pumpAndSettle();
      await press(field('demoSend'));
      expect(find.text('Practice only'), findsOneWidget);
      await press(field('demoProtection'));
      await press(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      expect(field('demoLock'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await press(field('demoExit'));
      await press(find.text('Open practice profile'));
      expect(find.text('Message hidden'), findsNothing);
      await press(field('demoChat-1'));
      expect(
        t.widget<TextField>(field('demoComposer')).textInputAction,
        TextInputAction.send,
      );
      expect(find.text('Practice only'), findsNothing);
      expect(field('demoLock'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      await press(field('demoExit'));
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('By phone'), findsOneWidget);
      expect(client.smsRequests, 0);
      expect(client.connections, 0);
      expect(client.loginAttempts, 0);
      expect(await storage.activeLogin(), isNull);
      expect(await storage.savedAccounts(), isEmpty);
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  void clipboard(Future<Object?> Function() read) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return read();
      if (call.method == 'Clipboard.hasStrings') return {'value': true};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'Rejected version offers QR or a separate external login on ${platform.name}',
      (t) async {
        const channel = MethodChannel('one.maxim/official_app');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return calls.length == 1;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        client.smsFailure = const MaxAuthFailure(AuthIssue.requestUpdate);
        await showLogin(t);
        Future<void> hit(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        final phone = find.byKey(const ValueKey('phone'));
        final web = find.byKey(const ValueKey('openMaxWeb'));
        expect(web, findsNothing);
        await t.enterText(phone, '+10000000000');
        await hit(find.text('Получить код'));
        expect(client.smsRequests, 1);
        expect(find.text(AuthIssue.requestUpdate.description), findsOneWidget);
        expect(find.byKey(const ValueKey('openQrLogin')), findsOneWidget);
        expect(find.text('Получить код'), findsNothing);
        expect(find.textContaining('не добавит профиль'), findsOneWidget);
        expect(calls, isEmpty);
        await hit(web);
        expect(calls.single.method, 'openMaxWeb');
        expect(calls.single.arguments, isNull);
        expect(client.loginAttempts, 0);
        expect(client.smsRequests, 1);
        expect(await storage.readToken(), isNull);
        await hit(web);
        expect(find.text('Откройте web.max.ru в браузере.'), findsOneWidget);
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        await hit(find.byKey(const ValueKey('backToNumber')));
        expect(t.widget<TextField>(phone).controller!.text, '+10000000000');
        expect(web, findsNothing);
        expect(client.smsRequests, 1);
        expect(client.codeAttempts, 0);
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );

    testWidgets(
      'Explicit paste fills four login fields without submitting on ${platform.name}',
      (t) async {
        var reads = 0;
        var fixture = '';
        clipboard(() async {
          reads++;
          return {'text': fixture};
        });
        await showLogin(t);
        Future<void> hit(Finder target) async {
          await t.ensureVisible(target);
          await t.pumpAndSettle();
          await t.tap(target);
          await t.pumpAndSettle();
        }

        Future<void> paste(String field, String value, String expected) async {
          fixture = value;
          final count = reads;
          await hit(
            find.byKey(
              ValueKey('paste${field[0].toUpperCase()}${field.substring(1)}'),
            ),
          );
          expect(reads, count + 1);
          final input = t.widget<TextField>(find.byKey(ValueKey(field)));
          expect(input.controller!.text, expected);
          expect(input.controller!.selection.baseOffset, expected.length);
          if (field != 'phone') expect(input.obscureText, isTrue);
        }

        await hit(find.text('По токену'));
        expect(reads, 0);
        final synthetic = 'sample-' * 42;
        await paste('webToken', '  $synthetic\n', synthetic);
        expect(client.loginAttempts, 0);
        expect(await storage.readToken(), isNull);
        await hit(find.text('По номеру'));
        await paste('phone', '+10000000000', '+10000000000');
        expect(client.smsRequests, 0);
        await hit(find.text('Получить код'));
        await paste('smsCode', ' 000012 ', '000012');
        expect(client.codeAttempts, 0);
        await hit(find.text('Подтвердить'));
        expect(client.lastCode, '000012');
        await hit(find.byTooltip('Показать'));
        await paste('password', '  example  ', '  example  ');
        expect(client.loginAttempts, 0);
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets(
    'Empty, denied, or mixed clipboard content cannot leak or submit',
    (t) async {
      Object? response;
      clipboard(() async {
        if (response is PlatformException) throw response;
        return response;
      });
      await showLogin(t);
      await t.tap(find.text('По токену'));
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('webToken'));
      for (final data in [
        null,
        PlatformException(code: 'private-fixture'),
        {'text': 'private-fixture and text'},
      ]) {
        response = data;
        await t.tap(find.byKey(const ValueKey('pasteWebToken')));
        await t.pumpAndSettle();
        expect(t.widget<TextField>(field).controller!.text, isEmpty);
        expect(find.textContaining('private-fixture'), findsNothing);
        expect(client.loginAttempts, 0);
      }
      await t.enterText(field, 'private-fixture and text');
      final submit = find.text('Войти по токену');
      await t.ensureVisible(submit);
      await t.pumpAndSettle();
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(client.loginAttempts, 0);
      expect(find.textContaining('без пробелов и переносов'), findsOneWidget);
    },
  );

  testWidgets('Late clipboard result never replaces newer typing', (t) async {
    final reply = Completer<Object?>();
    clipboard(() => reply.future);
    await showLogin(t);
    final phone = find.byKey(const ValueKey('phone'));
    await t.tap(find.byKey(const ValueKey('pastePhone')));
    await t.pump();
    await t.enterText(phone, '+123');
    reply.complete({'text': '+10000000000'});
    await t.pumpAndSettle();
    expect(t.widget<TextField>(phone).controller!.text, '+123');
    expect(client.smsRequests, 0);
  });

  for (final confirmDuringWait in [true, false]) {
    testWidgets(
      'A resend delay preserves the code, confirm during wait: $confirmDuringWait',
      (t) async {
        client.resendWait = const Duration(seconds: 20);
        await showLogin(t);
        final scope = ProviderScope.containerOf(
          t.element(find.byType(LoginScreen)),
        );
        final ctrl = scope.read(sessionProvider.notifier);
        final field = find.byKey(const ValueKey('smsCode'));
        final resend = find.byKey(const ValueKey('resendSms'));
        Future<void> hit(Finder button) async {
          await t.ensureVisible(button);
          await t.pumpAndSettle();
          await t.tap(button);
          await t.pumpAndSettle();
        }

        await t.enterText(find.byKey(const ValueKey('phone')), '+10000000000');
        await hit(find.text('Получить код'));
        expect(t.widget<TextButton>(resend).onPressed, isNull);
        expect(t.widget<TextField>(field).enabled, isTrue);
        await t.enterText(field, '0012');
        await ctrl.resendSms();
        await t.pump(const Duration(seconds: 2));
        expect(ctrl.smsWait.value, greaterThan(0));
        expect(t.widget<TextField>(field).controller!.text, '0012');
        expect(repo.hasSmsChallenge, isTrue);
        expect(client.smsRequests, 1);
        if (confirmDuringWait) {
          await hit(find.text('Подтвердить'));
          expect(client.lastCode, '0012');
          expect(client.codeAttempts, 1);
          expect(repo.hasPasswordChallenge, isTrue);
        }
        await t.pump(const Duration(seconds: 21));
        expect(ctrl.smsWait.value, 0);
        expect(client.smsRequests, 1);
        if (!confirmDuringWait) {
          expect(t.widget<TextButton>(resend).onPressed, isNotNull);
          expect(t.widget<TextField>(field).controller!.text, '0012');
          client.resendWait = null;
          await hit(resend);
          expect(client.smsRequests, 2);
          expect(t.widget<TextField>(field).controller!.text, isEmpty);
        }
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets(
    'iOS delayed call: a refusal belongs to the manual resend, not the timer',
    (t) async {
      await showLogin(t);
      final phone = find.byKey(const ValueKey('phone'));
      final code = find.byKey(const ValueKey('smsCode'));
      final resend = find.byKey(const ValueKey('resendSms'));
      Future<void> press(Finder button) async {
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
      }

      await t.enterText(phone, '+10000000000');
      await press(find.text('Получить код'));
      expect(code, findsOneWidget);
      expect(client.smsRequests, 1);
      expect(repo.hasSmsChallenge, isTrue);
      client.smsFailure = const MaxAuthFailure(AuthIssue.requestRejected);
      await t.pump(const Duration(seconds: 65));
      await t.pumpAndSettle();
      expect(t.widget<TextButton>(resend).onPressed, isNotNull);
      expect(client.smsRequests, 1);
      expect(repo.hasSmsChallenge, isTrue);
      expect(find.text(AuthIssue.requestRejected.description), findsNothing);

      await press(resend);
      expect(client.smsRequests, 2);
      expect(client.codeAttempts, 0);
      expect(find.text(AuthIssue.requestRejected.description), findsOneWidget);
      expect(phone, findsOneWidget);
      expect(code, findsNothing);
      expect(repo.hasSmsChallenge, isFalse);
      await t.pump(const Duration(seconds: 65));
      expect(client.smsRequests, 2);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS keeps only unsent SMS input and clears it on resend or 2FA',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [authRepositoryProvider.overrideWithValue(repo)],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      final code = find.byKey(const ValueKey('smsCode'));
      final password = find.byKey(const ValueKey('password'));
      await tester.enterText(
        find.byKey(const ValueKey('phone')),
        '+10000000000',
      );
      await tap('Получить код');
      await tap('Подтвердить');
      expect(find.text('Введите код для входа.'), findsOneWidget);
      expect(client.codeAttempts, 0);
      final codeController = tester.widget<TextField>(code).controller!;
      for (var attempt = 1; attempt <= 2; attempt++) {
        await tester.enterText(code, '0012');
        client.isConnected = false;
        client.connectFailure = const MaxTimeout('internal detail');
        await tap('Подтвердить');
        expect(find.textContaining('Код не отправлен'), findsOneWidget);
        expect(find.textContaining('internal detail'), findsNothing);
        expect(client.codeAttempts, 0);
        expect(client.smsRequests, attempt);
        expect(tester.widget<TextField>(code).obscureText, isTrue);
        expect(codeController.text, '0012');
        client.connectFailure = null;
        if (attempt == 1) {
          await tester.pump(const Duration(seconds: 31));
          await tap('Запросить код ещё раз');
          expect(codeController.text, isEmpty);
        }
      }
      await tap('Повторить подтверждение');
      expect(client.codeAttempts, 1);
      expect(client.smsRequests, 2);
      expect(codeController.text, isEmpty);
      expect(password, findsOneWidget);
      await tester.enterText(password, 'example');
      await tester.tap(find.byTooltip('Показать'));
      await tester.pumpAndSettle();
      client.passwordFailure = const MaxAuthFailure(AuthIssue.passwordRejected);
      await tap('Войти');
      expect(find.text(AuthIssue.passwordRejected.description), findsOneWidget);
      expect(tester.widget<TextField>(password).controller!.text, isEmpty);
      expect(tester.widget<TextField>(password).obscureText, isTrue);
      expect(repo.hasPasswordChallenge, isTrue);
      expect(client.codeAttempts, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'A code stays local until confirmation and is discarded on phone edit',
    (t) async {
      await showLogin(t);
      final phone = find.byKey(const ValueKey('phone'));
      final code = find.byKey(const ValueKey('smsCode'));
      Future<void> hit(Finder target) async {
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
      }

      await t.enterText(phone, '8 (000) 000-00-00');
      await hit(find.text('Получить код'));
      expect(client.lastPhone, '+70000000000');
      expect(find.text('Изменить номер'), findsOneWidget);
      expect(find.text('По токену'), findsNothing);
      final group = find.ancestor(
        of: code,
        matching: find.byType(AutofillGroup),
      );
      expect(
        t.widget<AutofillGroup>(group).onDisposeAction,
        AutofillContextAction.cancel,
      );
      expect(t.widget<TextField>(code).autofillHints, [
        AutofillHints.oneTimeCode,
      ]);
      final resend = find.byKey(const ValueKey('resendSms'));
      expect(t.widget<TextButton>(resend).onPressed, isNull);
      await t.enterText(code, '001234');
      await t.pump(const Duration(seconds: 31));
      await t.pumpAndSettle();
      expect(t.widget<TextButton>(resend).onPressed, isNotNull);
      expect(t.widget<TextField>(code).controller!.text, '001234');
      expect(client.smsRequests, 1);
      expect(client.codeAttempts, 0);
      await hit(find.byKey(const ValueKey('editLoginPhone')));
      expect(code, findsNothing);
      expect(find.text('По токену'), findsOneWidget);
      expect(client.smsRequests, 1);
      expect(client.codeAttempts, 0);
      await t.enterText(phone, '+81 00 0000 0000');
      await hit(find.text('Получить код'));
      expect(client.lastPhone, '+810000000000');
      expect(t.widget<TextField>(code).controller!.text, isEmpty);
      await t.enterText(code, '001234');
      await hit(find.text('Подтвердить'));
      expect(client.lastCode, '001234');
      expect(client.codeAttempts, 1);
      expect(find.text('Изменить номер'), findsOneWidget);
      expect(find.text('По токену'), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Pasting a full SMS never combines digits or uses up the challenge',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [authRepositoryProvider.overrideWithValue(repo)],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('phone')),
        '+10000000000',
      );
      await tester.tap(find.text('Получить код'));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('smsCode'));
      Future<void> confirm() async {
        final button = find.text('Подтвердить');
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      for (final invalid in [
        'Код 0012 действует 5 минут',
        '0012 34',
        '00-12',
      ]) {
        await tester.enterText(field, invalid);
        await confirm();
        expect(find.textContaining('Введите только цифры'), findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(client.codeAttempts, 0);
        expect(repo.hasSmsChallenge, isTrue);
      }
      await tester.enterText(field, ' 0012 ');
      await tester.pumpAndSettle();
      expect(client.codeAttempts, 0);
      await confirm();
      expect(client.codeAttempts, 1);
      expect(client.lastCode, '0012');
      expect(client.smsRequests, 1);
      expect(find.byKey(const ValueKey('password')), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  Future<ProviderContainer> awaitingCode() async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(repo),
        sessionProvider.overrideWith(
          () => SessionController(
            initial: const SessionState(status: SessionStatus.signedOut),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionProvider.notifier).requestSms('+10000000000');
    return container;
  }

  testWidgets(
    'A short call is explained before requesting and at code entry',
    (t) async {
      await showLogin(t);
      final phone = find.byKey(const ValueKey('phone'));
      final code = find.byKey(const ValueKey('smsCode'));
      final callHelp = find.byKey(const ValueKey('callCodeHelp'));
      Future<void> hit(String label) async {
        final button = find.text(label);
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
      }

      expect(find.textContaining('короткий звонок'), findsOneWidget);
      expect(callHelp, findsNothing);
      await t.enterText(phone, '+10000000000');
      await hit('Получить код');
      expect(find.textContaining('Коды подтверждения'), findsOneWidget);
      expect(
        t.widget<Text>(callHelp).data,
        contains('последние 6 цифр номера звонящего'),
      );
      expect(t.widget<TextField>(code).controller!.text, isEmpty);
      await t.enterText(code, '001234');
      expect(client.codeAttempts, 0);
      await hit('Подтвердить');
      expect(client.lastCode, '001234');
      expect(client.codeAttempts, 1);
      expect(client.smsRequests, 1);
      expect(callHelp, findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'A country pick accepts local digits and does not request a code until submit',
    (t) async {
      await showLogin(t);
      expect(find.text('Условия использования MAXIM'), findsNothing);
      final country = find.byKey(const ValueKey('dialCountry'));
      final input = find.byKey(const ValueKey('phone'));
      await t.ensureVisible(country);
      await t.tap(country);
      await t.pumpAndSettle();
      final search = find.byKey(const ValueKey('dialSearch'));
      await t.enterText(search, '+7');
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('dial-RU')), findsOneWidget);
      expect(find.byKey(const ValueKey('dial-KZ')), findsOneWidget);
      await t.enterText(search, 'Узбек');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('dial-UZ')));
      await t.pumpAndSettle();
      await t.enterText(input, '90 000 00 00');
      await t.pumpAndSettle();
      expect(client.smsRequests, 0);
      final submit = find.text('Получить код');
      await t.ensureVisible(submit);
      await t.pumpAndSettle();
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(client.smsRequests, 1);
      expect(client.lastPhone, '+998900000000');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'Changing country after international paste keeps the local part',
    (t) async {
      await showLogin(t);
      final country = find.byKey(const ValueKey('dialCountry'));
      final input = find.byKey(const ValueKey('phone'));
      clipboard(() async => {'text': '+7 (700) 000 00 00'});
      final paste = find.byKey(const ValueKey('pastePhone'));
      await t.ensureVisible(paste);
      await t.tap(paste);
      await t.pumpAndSettle();
      expect(find.text('Казахстан'), findsOneWidget);
      await t.ensureVisible(country);
      await t.tap(country);
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('dialSearch')), '+375');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('dial-BY')));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).controller!.text, '7000000000');
      await t.enterText(input, '11');
      final submit = find.text('Получить код');
      await t.ensureVisible(submit);
      await t.pumpAndSettle();
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(client.smsRequests, 0);
      expect(find.textContaining('Проверьте страну'), findsOneWidget);
    },
  );

  testWidgets('Reject a short +7 number before requesting a code', (t) async {
    await showLogin(t);
    final input = find.byKey(const ValueKey('phone'));
    await t.enterText(input, '+7 000 000 00 0');
    final request = find.text('Получить код');
    await t.ensureVisible(request);
    await t.pumpAndSettle();
    await t.tap(request);
    await t.pumpAndSettle();
    expect(client.smsRequests, 0);
    expect(find.textContaining('10 цифр'), findsOneWidget);
    await t.enterText(input, '+7 000 000 00 00');
    await t.pumpAndSettle();
    expect(find.textContaining('10 цифр'), findsNothing);
    expect(client.smsRequests, 0);
    await t.ensureVisible(request);
    await t.pumpAndSettle();
    await t.tap(request);
    await t.pumpAndSettle();
    expect(client.smsRequests, 1);
    expect(find.textContaining('Коды подтверждения'), findsOneWidget);
  });

  test('Editing clears phone errors and preserves restore retry', () async {
    await storage.writeToken('saved');
    await storage.writeTokenKind('ios');
    client.failure = const MaxTimeout('test');
    final container = ProviderContainer(
      overrides: [authRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);
    final controller = container.read(sessionProvider.notifier);
    await Future<void>.delayed(Duration.zero);
    final failed = container.read(sessionProvider);
    expect(failed.canRetryRestore, isTrue);
    expect(failed.error, isNotNull);
    controller.phoneEdited();
    expect(container.read(sessionProvider), same(failed));

    for (final invalid in ['123', '+7 000 000 00 0']) {
      await controller.requestSms(invalid);
      final invalidState = container.read(sessionProvider);
      expect(invalidState.error, isNotNull);
      expect(invalidState.requestIssue, isNull);
      expect(invalidState.canRetryRestore, isTrue);
      controller.phoneEdited();
      final edited = container.read(sessionProvider);
      expect(edited.error, isNull);
      expect(edited.canRetryRestore, isTrue);
      expect(controller.smsWait.value, 0);
      expect(client.smsRequests, 0);
    }

    client.failure = null;
    await controller.retryRestore();
    expect(container.read(sessionProvider).status, SessionStatus.signedIn);
    expect(client.loginAttempts, 2);
  });

  testWidgets('Repeated SMS request errors stay visible on a short screen', (
    t,
  ) async {
    client.smsFailure = const MaxAuthFailure(AuthIssue.requestRejected);
    await showLogin(t);
    await t.enterText(find.byKey(const ValueKey('phone')), '+10000000000');
    t.view.physicalSize = const Size(320, 210);
    await t.pumpAndSettle();
    final request = find.text('Получить код');
    final error = find.text(AuthIssue.requestRejected.description);
    final viewport = t.getRect(find.byType(SingleChildScrollView));
    for (var attempt = 1; attempt <= 2; attempt++) {
      await t.ensureVisible(request);
      await t.pumpAndSettle();
      if (attempt == 2) {
        expect(t.getRect(error).bottom, lessThan(viewport.top));
      }
      await t.tap(request);
      await t.pumpAndSettle();
      expect(client.smsRequests, attempt);
      expect(error, findsOneWidget);
      expect(t.getRect(error).top, greaterThanOrEqualTo(viewport.top));
      expect(t.getRect(error).bottom, lessThanOrEqualTo(viewport.bottom));
    }
  });

  testWidgets('Password setup shows the MAX phone settings and next step', (
    t,
  ) async {
    client.smsFailure = const MaxAuthFailure(AuthIssue.codeSetupRequired);
    await showLogin(t);
    final field = find.byKey(const ValueKey('phone'));
    await t.enterText(field, '+10000000000');
    final button = find.text('Получить код');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.text('MAX просит установить пароль для входа'), findsOneWidget);
    expect(
      find.textContaining('«Безопасность» → «Пароль для входа»'),
      findsOneWidget,
    );
    expect(
      find.text('Затем вернитесь в MAXIM и войдите снова.'),
      findsOneWidget,
    );
    expect(find.textContaining('SMS-13'), findsNothing);
    await t.enterText(field, '+10000000001');
    await t.pumpAndSettle();
    expect(find.text('MAX просит установить пароль для входа'), findsNothing);
    expect(client.smsRequests, 1);
  });

  testWidgets('SMS QA details are optional, local, and reset on edit', (
    t,
  ) async {
    final diagnostic = SmsDiagnostic.fromRefusal({
      'error': 'phone.test-fixture',
      'message': 'Please wait before trying again. 999999',
      'token': 'off-screen',
    });
    client.smsFailure = MaxAuthFailure(
      AuthIssue.requestRejected,
      smsDiagnostic: diagnostic,
    );
    await showLogin(t);
    final field = find.byKey(const ValueKey('phone'));
    await t.enterText(field, '+10000000000');
    final button = find.text('Получить код');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    final details = find.text('Сведения об отказе');
    expect(details, inspectSmsRefusals ? findsOneWidget : findsNothing);
    expect(find.byKey(const ValueKey('smsDetails')), findsNothing);
    if (inspectSmsRefusals) {
      await t.ensureVisible(details);
      await t.pumpAndSettle();
      await t.tap(details);
      await t.pumpAndSettle();
      expect(find.text(diagnostic.summary), findsOneWidget);
      expect(diagnostic.summary, endsWith('status  phone\nmessage  wait'));
    }
    await t.enterText(field, '+10000000001');
    await t.pumpAndSettle();
    expect(details, findsNothing);
    expect(find.text(diagnostic.summary), findsNothing);
    expect(client.smsRequests, 1);
  });

  testWidgets(
    'SMS refusal closes the connection. Editing or pasting clears the old failure',
    (t) async {
      client.smsFailure = const MaxAuthFailure(AuthIssue.requestRejected);
      await showLogin(t);
      final field = find.byKey(const ValueKey('phone'));
      final request = find.text('Получить код');
      final error = find.text(AuthIssue.requestRejected.description);
      clipboard(() async => {'text': '+10000000002'});
      await t.enterText(field, '+10000000000');
      for (final isPaste in [false, true]) {
        await t.ensureVisible(request);
        await t.pumpAndSettle();
        await t.tap(request);
        await t.pumpAndSettle();
        expect(error, findsOneWidget);
        expect(client.isConnected, isFalse);
        expect(repo.hasSmsChallenge, isFalse);
        final previous = client.smsRequests;
        if (isPaste) {
          final button = find.byKey(const ValueKey('pastePhone'));
          await t.ensureVisible(button);
          await t.pumpAndSettle();
          await t.tap(button);
        } else {
          await t.enterText(field, '+10000000001');
        }
        await t.pumpAndSettle();
        expect(
          t.widget<TextField>(field).controller!.text,
          isPaste ? '+10000000002' : '+10000000001',
        );
        expect(error, findsNothing);
        expect(client.smsRequests, previous);
      }
      client.smsFailure = null;
      await t.ensureVisible(request);
      await t.pumpAndSettle();
      await t.tap(request);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('smsCode')), findsOneWidget);
      expect(client.smsRequests, 3);
    },
  );

  testWidgets('Explicit wait prevents repeat requests and never auto-submits', (
    t,
  ) async {
    client.smsFailure = const MaxAuthFailure(
      AuthIssue.rateLimited,
      retryIn: Duration(seconds: 8),
    );
    await showLogin(t);
    final field = find.byKey(const ValueKey('phone'));
    final request = find.text('Получить код');
    await t.enterText(field, '+10000000000');
    await t.ensureVisible(request);
    await t.pumpAndSettle();
    await t.tap(request);
    await t.pumpAndSettle();
    expect(client.smsRequests, 1);
    final scope = ProviderScope.containerOf(t.element(field));
    final controller = scope.read(sessionProvider.notifier);
    expect(controller.smsWait.value, greaterThan(0));
    expect(request, findsNothing);
    expect(find.textContaining('Подождите ещё'), findsOneWidget);
    await controller.requestSms('+10000000000');
    expect(client.smsRequests, 1);
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(controller.smsWait.value, 0);
    expect(request, findsOneWidget);
    expect(client.smsRequests, 1);
    expect(find.byKey(const ValueKey('smsCode')), findsNothing);
  });

  for (final seconds in [7, 95]) {
    test(
      'Confirmation delay of $seconds seconds cannot shorten the pause',
      () async {
        final container = await awaitingCode();
        final controller = container.read(sessionProvider.notifier);
        client.codeFailure = MaxAuthFailure(
          AuthIssue.codeExpired,
          retryIn: Duration(seconds: seconds),
        );
        await controller.submitSmsCode('001234');
        expect(
          container.read(sessionProvider).requestIssue,
          AuthIssue.codeExpired,
        );
        expect(controller.smsWait.value, seconds < 30 ? 30 : seconds);
        expect(repo.hasSmsChallenge, isFalse);
        await controller.submitSmsCode('001234');
        await controller.requestSms('+10000000000');
        expect(client.codeAttempts, 1);
        expect(client.smsRequests, 1);
        controller.phoneEdited();
        expect(container.read(sessionProvider).error, isNull);
        expect(controller.smsWait.value, seconds < 30 ? 30 : seconds);
      },
    );
  }

  for (final valid in ['0012', '001234']) {
    test('Long input preserves a ${valid.length}-digit code attempt', () async {
      final container = await awaitingCode();
      final controller = container.read(sessionProvider.notifier);
      for (final invalid in ['0012345', '70000000000']) {
        await controller.submitSmsCode(invalid);
        final state = container.read(sessionProvider);
        expect(state.error, contains('Код длиннее 6 цифр'));
        expect(state.authFlow, AuthState.awaitingSms);
        expect(state.phone, '+10000000000');
        expect(repo.hasSmsChallenge, isTrue);
        expect(client.codeAttempts, 0);
      }
      await controller.submitSmsCode(valid);
      expect(client.codeAttempts, 1);
      expect(client.lastCode, valid);
      expect(client.smsRequests, 1);
      expect(container.read(sessionProvider).authFlow, AuthState.awaiting2fa);
    });
  }

  test('Editing the phone clears a request timeout without retrying', () async {
    client.smsFailure = const MaxTimeout('internal detail');
    final container = await awaitingCode();
    final controller = container.read(sessionProvider.notifier);
    expect(container.read(sessionProvider).error, contains('Нет связи'));
    controller.phoneEdited();
    expect(container.read(sessionProvider).error, isNull);
    expect(client.smsRequests, 1);
    expect(client.codeAttempts, 0);
  });

  for (final dropped in [false, true]) {
    test('Confirmation shows local reconnect, drop=$dropped', () async {
      final container = await awaitingCode();
      final controller = container.read(sessionProvider.notifier);
      final diagnostic = SmsDiagnostic.fromRefusal({
        'error': 'session',
        'message': '2FA required. Доступ ограничен. 001234 +10000000000',
        'token': 'private-fixture',
      });
      client.isConnected = !dropped;
      client.codeFailure = MaxAuthFailure(
        AuthIssue.codeRejected,
        retryIn: const Duration(seconds: 90),
        smsDiagnostic: diagnostic,
      );
      await controller.submitSmsCode('001234');
      final state = container.read(sessionProvider);
      expect(state.requestIssue, AuthIssue.codeRejected);
      expect(controller.smsWait.value, 90);
      expect(client.connections, dropped ? 2 : 1);
      expect(client.smsRequests, 1);
      expect(client.codeAttempts, 1);
      expect(diagnostic.summary, isNot(contains('reconnect')));
      expect(state.smsDiagnostic!.at, diagnostic.at);
      expect(state.smsDiagnostic!.summary.split('\n').skip(1), [
        'status  session',
        'message  2fa · denied · required',
        'reconnect  ${dropped ? 'yes' : 'no'}',
      ]);
      controller.phoneEdited();
      expect(container.read(sessionProvider).smsDiagnostic, isNull);
    });
  }

  test('Only standalone 2fa in a message yields a fixed label', () {
    for (final text in ['нужно (2fa)', '2Fa required']) {
      final diagnostic = SmsDiagnostic.fromRefusal({'message': text});
      expect(diagnostic.summary, contains('message  2fa'));
    }
    final diagnostic = SmsDiagnostic.fromRefusal({
      'reason': '2fa',
      'message': '2 12fa 2fa3 2faтекст префикс2fa tag_2fa 2 fa',
    });
    expect(diagnostic.hasHints, isFalse);
  });

  test('Reconnection alone never creates a diagnostic', () async {
    final container = await awaitingCode();
    final controller = container.read(sessionProvider.notifier);
    client.isConnected = false;
    client.codeFailure = const MaxAuthFailure(AuthIssue.codeRejected);
    await controller.submitSmsCode('0012');
    expect(client.connections, 2);
    expect(
      container.read(sessionProvider).requestIssue,
      AuthIssue.codeRejected,
    );
    expect(container.read(sessionProvider).smsDiagnostic, isNull);
  });

  test('A timeout after sending a code never allows replay', () async {
    final container = await awaitingCode();
    final controller = container.read(sessionProvider.notifier);
    client.codeFailure = const MaxTimeout('internal detail');
    await controller.submitSmsCode('0012');
    final failed = container.read(sessionProvider);
    expect(failed.error, isNot(contains('internal detail')));
    expect(failed.canRetrySmsCode, isFalse);
    expect(failed.authFlow, AuthState.unauthenticated);
    expect(repo.hasSmsChallenge, isFalse);
    expect(failed.error, contains('Нет связи'));
    controller.phoneEdited();
    expect(container.read(sessionProvider).error, isNull);
    await controller.submitSmsCode('0012');
    expect(client.codeAttempts, 1);
    expect(client.smsRequests, 1);
  });

  for (final needsPassword in [false, true]) {
    test('Distinguish login rejection after SMS, 2FA=$needsPassword', () async {
      final container = await awaitingCode();
      final controller = container.read(sessionProvider.notifier);
      client.needsPassword = needsPassword;
      client.failure = const MaxLoginFailed('internal detail');
      await controller.submitSmsCode('0012');
      if (needsPassword) await controller.submit2fa('example');
      final failed = container.read(sessionProvider);
      expect(failed.error, AuthIssue.loginRejected.description);
      expect(failed.status, SessionStatus.signedOut);
      expect(failed.authFlow, AuthState.unauthenticated);
      expect(client.loginAttempts, 1);
      expect(repo.hasPasswordChallenge, isFalse);
      expect(await storage.readToken(), isNull);
    });
  }

  test(
    'Preserve more specific login failures and unrelated login paths',
    () async {
      client.needsPassword = false;
      for (final error in const [
        InvalidSession(),
        MaxAuthFailure(AuthIssue.rateLimited),
      ]) {
        client.failure = error;
        await repo.requestSms('+10000000000');
        await expectLater(repo.submitSmsCode('0012'), throwsA(same(error)));
      }
      const generic = MaxLoginFailed('internal detail');
      client.failure = generic;
      await expectLater(repo.loginWithToken('example'), throwsA(same(generic)));
      await storage.writeTokenKind('ios');
      await storage.writeToken('saved');
      await expectLater(repo.tryRestoreSession(), throwsA(same(generic)));
      expect(await storage.readToken(), 'saved');
    },
  );

  test(
    'Retry uses the saved iOS session without disclosing server errors',
    () async {
      await storage.writeToken('saved');
      await storage.writeTokenKind('ios');
      client.failure = const MaxTimeout('sensitive detail');
      final container = ProviderContainer(
        overrides: [authRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final controller = container.read(sessionProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      final failed = container.read(sessionProvider);
      expect(failed.status, SessionStatus.signedOut);
      expect(failed.canRetryRestore, isTrue);
      expect(failed.error, isNot(contains('sensitive detail')));
      expect(await storage.readToken(), 'saved');
      expect(client.isConnected, isFalse);

      await controller.resetLogin();
      expect(container.read(sessionProvider).canRetryRestore, isTrue);
      client.failure = null;
      await controller.retryRestore();
      expect(client.lastDeviceType, 'IOS');
      expect(container.read(sessionProvider).status, SessionStatus.signedIn);
      expect(await storage.readMyUserId(), 42);
      client.invalidated!();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(sessionProvider).status, SessionStatus.signedOut);
      expect(await storage.readToken(), isNull);
      expect(client.isConnected, isFalse);
    },
  );

  for (final restoring in [false, true]) {
    test(
      'Revocation wins over delayed profile write, restoring=$restoring',
      () async {
        final delayed = _DelayedStorage();
        if (restoring) {
          await delayed.writeToken('saved');
          await delayed.writeTokenKind('web');
        }
        final container = ProviderContainer(
          overrides: [
            authRepositoryProvider.overrideWithValue(
              AuthRepository(client: client, storage: delayed),
            ),
          ],
        );
        addTearDown(container.dispose);
        final seen = <SessionStatus>[];
        container.listen(sessionProvider, (_, next) => seen.add(next.status));
        final controller = container.read(sessionProvider.notifier);
        if (!restoring) await Future<void>.delayed(Duration.zero);
        final login = restoring ? null : controller.loginWithToken('first');
        await delayed.writing.future;
        final duplicate = controller.loginWithToken('overlap');
        client.invalidated!();
        await Future<void>.delayed(Duration.zero);
        delayed.resume.complete();
        if (login != null) await login;
        await duplicate;
        await Future<void>.delayed(Duration.zero);
        expect(client.loginAttempts, 1);
        expect(seen, isNot(contains(SessionStatus.signedIn)));
        expect(container.read(sessionProvider).status, SessionStatus.signedOut);
        expect(container.read(sessionProvider).error, contains('истекла'));
        expect(await delayed.readMyUserId(), isNull);
        expect(await delayed.readToken(), isNull);
        expect(await delayed.readTokenKind(), isNull);

        client.profile = 51;
        await controller.loginWithToken('second');
        expect(container.read(sessionProvider).status, SessionStatus.signedIn);
        expect(await delayed.readMyUserId(), 51);
        await controller.logout();
        expect(container.read(sessionProvider).status, SessionStatus.signedOut);
        expect(await delayed.readToken(), isNull);
        expect(client.isConnected, isFalse);
      },
    );
  }

  test(
    'Explicit rejection clears the session but keeps the installation ID',
    () async {
      final installation = await storage.readOrCreateDeviceId();
      await storage.writeToken('saved');
      await storage.writeTokenKind('android');
      await storage.writeMyUserId(10);
      client.failure = const InvalidSession();
      await expectLater(
        repo.tryRestoreSession(),
        throwsA(isA<InvalidSession>()),
      );
      expect(client.lastDeviceType, 'ANDROID');
      expect(await storage.readToken(), isNull);
      expect(await storage.readTokenKind(), isNull);
      expect(await storage.readMyUserId(), isNull);
      expect(await storage.readOrCreateDeviceId(), installation);
    },
  );

  test('Saved WEB login cannot change account on restore', () async {
    final installation = await storage.readOrCreateDeviceId();
    await storage.writeToken('saved-test-fixture');
    await storage.writeTokenKind('web');
    await storage.writeMyUserId(10);
    client.profile = 51;
    await expectLater(repo.tryRestoreSession(), throwsA(isA<InvalidSession>()));
    expect(client.lastDeviceType, 'WEB');
    expect(client.myProfileId, isNull);
    expect(client.isConnected, isFalse);
    expect(await storage.readMyUserId(), isNull);
    expect(await storage.readToken(), isNull);
    expect(await storage.readOrCreateDeviceId(), installation);
  });

  test(
    'An unconfirmed profile never reuses the old account or stores a key',
    () async {
      await storage.writeMyUserId(10);
      client.profile = null;
      await expectLater(
        repo.loginWithToken('unconfirmed'),
        throwsA(isA<MaxError>()),
      );
      expect(client.isConnected, isFalse);
      expect(await storage.readToken(), isNull);
      expect(await storage.readTokenKind(), isNull);
    },
  );

  test(
    'Changing login method discards both SMS and password challenges',
    () async {
      await repo.requestSms('+10000000000');
      expect(await repo.submitSmsCode('1234'), AuthState.awaiting2fa);
      expect(repo.hasPasswordChallenge, isTrue);
      await repo.loginWithToken('current');
      expect(client.lastDeviceType, 'WEB');
      expect(await storage.readTokenKind(), 'web');
      expect(await storage.readMyUserId(), 42);
      expect(repo.hasPasswordChallenge, isFalse);
      await expectLater(repo.submitSmsCode('1234'), throwsStateError);
      await expectLater(repo.submit2fa('unused'), throwsStateError);
      await repo.logout();
      expect(client.myProfileId, isNull);
      expect(await storage.readMyUserId(), isNull);

      client.profile = 51;
      await repo.loginWithToken('next');
      expect(await storage.readMyUserId(), 51);
      expect(await storage.readToken(), 'next');
    },
  );
}
