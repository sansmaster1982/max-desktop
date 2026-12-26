import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';
import 'package:maxim_messenger/ui/screens/privacy_ios_copy.g.dart';
import 'package:maxim_messenger/ui/screens/privacy_policy_screen.dart';
// Exercise url_launcher without opening a mail client or browser.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _OfflineLauncher extends UrlLauncherPlatform {
  String? lastUrl;

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    lastUrl = url;
    return false;
  }
}

class _SignedOut extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedOut);

  @override
  Future<void> resetLogin() async {}
}

void main() {
  const published = bool.fromEnvironment('MAXIM_IOS_PAGES_PUBLISHED');
  const docs =
      'https://github.com/sansmaster1982/max-desktop/blob/main/docs/ios/';
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final launcher = _OfflineLauncher();

  tearDown(() => setUiLanguage('ru'));

  test(
    'Offline iOS notices include support and account deletion in both languages',
    () {
      for (final notice in [privacyIosRU, privacyIosEN]) {
        expect(notice.first.title, contains('iOS'));
        expect(notice.every((s) => s.paragraphs.isNotEmpty), isTrue);
        final links = notice.expand((s) => s.links.values);
        expect(links, contains('mailto:support@darkmsg.ru'));
        expect(links, contains('https://legal.max.ru/pp'));
        expect(links.any((s) => s.contains('kak_udalit_svoi_prophil')), isTrue);
        expect(links.every((s) => Uri.parse(s).isAbsolute), isTrue);
      }
    },
  );

  // With no browser or mail app registered, the fallback dialog must expose
  // the exact destination for copying. No network connection is made.
  Future<void> checkPage(WidgetTester t, String button, String path) async {
    final entry = find.byKey(Key(button));
    expect(entry, published ? findsOneWidget : findsNothing);
    if (!published) return;
    await t.ensureVisible(entry);
    await t.pumpAndSettle();
    await t.tap(entry);
    await t.pumpAndSettle();
    expect(launcher.lastUrl, '$docs$path');
    expect(find.text('$docs$path'), findsOneWidget);
    await t.tap(find.text(uiText('Закрыть')).last);
    await t.pumpAndSettle();
  }

  for (final language in ['ru', 'en']) {
    testWidgets('iOS privacy and support work before sign-in in $language', (
      t,
    ) async {
      final previous = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      setUiLanguage(language);
      final ru = language == 'ru';
      await t.binding.setSurfaceSize(const Size(340, 620));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith(_SignedOut.new)],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await t.pumpAndSettle();
      final policy = find.byKey(const ValueKey('loginPrivacy'));
      await t.ensureVisible(policy);
      await t.pumpAndSettle();
      await t.tap(policy);
      await t.pumpAndSettle();
      expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
      for (final russian in [ru, !ru]) {
        final notice = russian ? privacyIosRU : privacyIosEN;
        expect(find.text(notice.first.title), findsOneWidget);
        await checkPage(
          t,
          'onlinePrivacyPolicy',
          russian ? 'privacy.md' : 'privacy.md#maxim-for-ios-privacy-policy',
        );
        if (russian == ru) {
          final switchLanguage = find.text(ru ? 'English' : 'Русский');
          await t.ensureVisible(switchLanguage);
          await t.pumpAndSettle();
          await t.tap(switchLanguage);
          await t.pumpAndSettle();
        }
      }
      expect(uiLanguage, language);
      await t.pageBack();
      await t.pumpAndSettle();
      final support = find.byKey(const ValueKey('loginSupport'));
      await t.ensureVisible(support);
      await t.pumpAndSettle();
      await t.tap(support);
      await t.pumpAndSettle();
      expect(find.text('support@darkmsg.ru'), findsOneWidget);
      await checkPage(
        t,
        'onlineIosSupport',
        ru ? 'support.md' : 'support.md#maxim-for-ios-support',
      );
      await t.tap(find.text(uiText('Написать письмо')));
      await t.pumpAndSettle();
      expect(launcher.lastUrl, 'mailto:support@darkmsg.ru');
      expect(find.text(uiText('Не удалось открыть ссылку')), findsOneWidget);
      expect(find.text('support@darkmsg.ru'), findsNWidgets(2));
      await t.tap(find.text(uiText('Закрыть')).last);
      await t.pumpAndSettle();
      await t.tap(find.text(uiText('Закрыть')));
      await t.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    }, variant: ios);
  }
}
