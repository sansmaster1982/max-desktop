import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/app.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat_preview.dart';
import 'package:maxim_messenger/l10n/catalog.dart';
import 'package:maxim_messenger/l10n/language.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';
import 'package:maxim_messenger/ui/screens/main_shell.dart';
import 'package:maxim_messenger/ui/screens/settings_screen.dart';
import 'package:maxim_messenger/ui/widgets/date_divider.dart';

class _Client extends Fake implements MaxClient {
  @override
  int? get myProfileId => null;
  @override
  String? get maskedPhone => null;
}

class _LoggedOut extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedOut);

  @override
  Future<void> resetLogin() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(() {
    appLanguage.value = null;
    setUiLanguage('ru');
    Intl.defaultLocale = 'ru';
  });

  test('The desktop language order and every interpolation are intact', () {
    expect(languageNames.keys, ['ru', 'en', 'es', 'pt', 'fr', 'uz', 'be']);
    expect(appLocales.map((l) => l.toString()), [
      'ru',
      'en',
      'es',
      'pt_BR',
      'fr',
      'uz',
      'be',
    ]);
    List<String> slots(String text) =>
        RegExp(r'\{\d+\}').allMatches(text).map((m) => m[0]!).toList()..sort();
    for (final row in translations.entries) {
      expect(row.value, hasLength(6), reason: row.key);
      for (final value in row.value) {
        expect(value.trim(), isNotEmpty);
        expect(slots(value), slots(row.key), reason: row.key);
      }
    }
  });

  test(
    'Localize only labels. Preserve messages, names, and argument syntax',
    () {
      for (final code in languageNames.keys) {
        setUiLanguage(code);
        for (final body in [
          'Настройки',
          'Имя {0}',
          'Голосовое сообщение',
          '👋',
        ]) {
          expect(chatPreview(body, null), body);
          expect(uiText('Чат {0}', [body]), contains(body));
        }
        expect(
          chatPreview('', [
            {'type': 'PHOTO'},
          ]),
          uiText('Фото'),
        );
      }
    },
  );

  test('A rejected code request offers QR sign-in without an SMS tag', () {
    setUiLanguage('ru');
    const state = SessionState(
      status: SessionStatus.signedOut,
      requestIssue: AuthIssue.requestRejected,
    );
    const russian =
        'MAX отклонил запрос кода. Причина неизвестна. '
        'Попробуйте позже или войдите по QR-коду.';
    expect(state.error, russian);
    for (final code in languageNames.keys.skip(1)) {
      setUiLanguage(code);
      expect(state.error, isNot(russian));
      expect(state.error, contains('QR'));
      expect(state.error, isNot(contains('SMS-')));
    }
  });

  test('An SMS request error follows language changes without a retry', () {
    for (final issue in [
      AuthIssue.requestNoReason,
      AuthIssue.requestConflict,
      AuthIssue.requestPhone,
      AuthIssue.requestCheck,
      AuthIssue.requestUnreadable,
      AuthIssue.requestPassword,
      AuthIssue.codeSetupRequired,
      AuthIssue.requestUpdate,
    ]) {
      setUiLanguage('ru');
      final state = SessionState(
        status: SessionStatus.signedOut,
        requestIssue: issue,
      );
      final russian = state.error!;
      final suffix = RegExp(r'\(SMS-\d+\)$').firstMatch(russian)![0]!;
      for (final code in languageNames.keys.skip(1)) {
        setUiLanguage(code);
        expect(state.error, isNot(russian));
        expect(state.error, endsWith(suffix));
      }
    }
  });

  test('Device preference order, fallback, restoration and reset', () async {
    final first = LanguagePreference();
    expect(
      first.resolve([const Locale('it'), const Locale('pt', 'PT')], appLocales),
      const Locale('pt', 'BR'),
    );
    expect(first.resolve([const Locale('ja')], appLocales), const Locale('ru'));
    expect(first.resolve(null, appLocales), const Locale('ru'));
    expect(await Future.wait([first.select('uz'), first.select('be')]), [
      true,
      true,
    ]);
    final restored = LanguagePreference();
    await restored.restore();
    expect(restored.value, 'be');
    expect(await restored.select('invalid'), isFalse);
    expect(await restored.select(null), isTrue);
    await first.restore();
    expect(first.value, isNull);
  });

  Future<void> mount(
    WidgetTester tester,
    TargetPlatform platform,
    Widget home,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.localesTestValue = [const Locale('es', 'MX')];
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_LoggedOut.new),
          maxClientProvider.overrideWithValue(_Client()),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(MaxConnectionState.connected),
          ),
        ],
        child: MaximView(home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> change(WidgetTester tester, String code) async {
    final button = find.byIcon(Icons.language_rounded);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(button.hitTestable(), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final item = find.byKey(ValueKey('locale-$code'));
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('Switch locale on $platform in settings, including system', (
      tester,
    ) async {
      await mount(tester, platform, const SettingsScreen());
      expect(find.text('Ajustes'), findsOneWidget);
      for (final entry
          in {
            'en': 'Settings',
            'uz': 'Sozlamalar',
            'be': 'Налады',
            'pt': 'Configurações',
            'ru': 'Настройки',
            'es': 'Ajustes',
            'fr': 'Paramètres',
          }.entries) {
        await change(tester, entry.key);
        expect(uiLanguage, entry.key);
        expect(find.text(entry.value), findsOneWidget);
        expect(find.text(languageNames[entry.key]!), findsOneWidget);
        expect(
          Localizations.localeOf(
            tester.element(find.byIcon(Icons.language_rounded)),
          ).languageCode,
          entry.key,
        );
        expect(DateDivider.formatLabel(DateTime(2020, 1, 1)), contains('2020'));
      }
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
      await tester.pumpAndSettle();
      expect(uiLanguage, 'fr');
      await change(tester, 'system');
      expect(uiLanguage, 'en');
      expect(find.text('Settings'), findsOneWidget);
      tester.platformDispatcher.localesTestValue = [const Locale('ru')];
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Keep the login form intact on $platform', (tester) async {
      await mount(tester, platform, const LoginScreen());
      expect(find.text('Iniciar sesión en MAXIM'), findsOneWidget);
      final field = find.byType(EditableText).first;
      await tester.enterText(field, '1234567');
      // Let the editable finish scrolling the caret into view before
      // scrolling back to the language button on a 320-pixel screen.
      await tester.pumpAndSettle();
      final before = tester.widget<EditableText>(field).controller;
      final original = before.text;
      for (final code in languageNames.keys) {
        await change(tester, code);
        expect(find.text(uiText('Вход в MAXIM')), findsOneWidget);
        expect(tester.widget<EditableText>(field).controller, same(before));
        expect(before.text, original);
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('The same navigation widget follows language changes', (
    tester,
  ) async {
    await mount(
      tester,
      TargetPlatform.android,
      Scaffold(
        bottomNavigationBar: MaxNavigation(
          index: 2,
          unreadChats: 2,
          onSelect: (_) {},
        ),
      ),
    );
    expect(find.text('Ajustes'), findsOneWidget);
    appLanguage.value = 'fr';
    await tester.pumpAndSettle();
    expect(find.text('Discussions'), findsOneWidget);
    expect(find.text('Paramètres'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
