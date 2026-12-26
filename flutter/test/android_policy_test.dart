import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';
import 'package:maxim_messenger/ui/screens/privacy_copy.g.dart';
import 'package:maxim_messenger/ui/screens/privacy_policy_screen.dart';

class _SignedOut extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedOut);

  @override
  Future<void> resetLogin() async {}
}

void main() {
  tearDown(() => setUiLanguage('ru'));

  test(
    'Both bundled notices include every section, contact and removal links',
    () {
      for (final notice in [privacyRU, privacyEN]) {
        expect(notice, hasLength(10));
        expect(notice.every((s) => s.paragraphs.isNotEmpty), isTrue);
        final links = notice.expand((s) => s.links.values).toList();
        expect(links, hasLength(8));
        for (final address in links) {
          expect(
            address == 'mailto:support@darkmsg.ru' ||
                (Uri.parse(address).scheme == 'https' &&
                    Uri.parse(address).host.isNotEmpty),
            isTrue,
          );
        }
        expect(links.where((s) => s.startsWith('mailto:')), hasLength(2));
        expect(links.any((s) => s.contains('kak_udalit_svoi_prophil')), isTrue);
      }
    },
  );

  testWidgets(
    'Policy is available before login and returns to the same form',
    (t) async {
      await t.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith(_SignedOut.new)],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await t.pumpAndSettle();
      final entry = find.byKey(const ValueKey('loginPrivacy'));
      await t.ensureVisible(entry);
      await t.pumpAndSettle();
      await t.tap(entry);
      await t.pumpAndSettle();
      expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
      expect(find.text(privacyRU.first.title), findsOneWidget);
      expect(find.text('Открыть на GitHub'), findsOneWidget);
      await t.tap(find.text('English'));
      await t.pumpAndSettle();
      expect(find.text(privacyEN.first.title), findsOneWidget);
      expect(find.text('Open on GitHub'), findsOneWidget);
      expect(uiLanguage, 'ru');
      await t.pageBack();
      await t.pumpAndSettle();
      expect(entry, findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Notice remains readable at 200% and links can be reached', (
    t,
  ) async {
    setUiLanguage('en');
    await t.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: PrivacyPolicyScreen(),
        ),
      ),
    );
    await t.pumpAndSettle();
    final support = find.text(privacyEN.last.title);
    await t.scrollUntilVisible(
      support,
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    await t.tap(support);
    await t.pumpAndSettle();
    expect(find.text(privacyEN.last.paragraphs.first), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
