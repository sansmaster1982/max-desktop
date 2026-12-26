import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_profile.dart';
import 'package:maxim_messenger/ui/demo/demo_settings.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

void main() {
  late DemoSettings settings;
  late DemoProfile profile;
  setUp(() {
    settings = DemoSettings();
    profile = DemoProfile();
  });
  tearDown(() {
    settings.dispose();
    profile.dispose();
  });

  Future<void> showSettings(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
          home: Scaffold(
            body: DemoSettingsPanel(settings: settings, profile: profile),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder control(String key) => find.byKey(Key(key));
  Future<void> tap(WidgetTester tester, String key) async {
    final item = control(key);
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Name is required, edits are local, cancel preserves both fields',
    (tester) async {
      await showSettings(tester);
      await tap(tester, 'demoEditProfile');
      await tester.enterText(control('demoName'), '  ');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(control('demoSaveProfile')).onPressed,
        isNull,
      );
      await tester.enterText(control('demoName'), '  Настя  ');
      await tester.enterText(control('demoAbout'), ' Привет! ');
      await tap(tester, 'demoSaveProfile');
      expect(settings.name, 'Настя');
      expect(settings.about, 'Привет!');
      expect(find.text('Привет!'), findsWidgets);

      await tap(tester, 'demoEditProfile');
      await tester.enterText(control('demoName'), 'Вика');
      await tester.enterText(control('demoAbout'), '');
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(settings.name, 'Настя');
      expect(settings.about, 'Привет!');
      final other = DemoSettings();
      addTearDown(other.dispose);
      expect(other.name, isNot(settings.name));
      expect(other.about, isEmpty);
    },
  );

  testWidgets(
    'Preferences are scoped to one visit and lock follows chat state',
    (tester) async {
      await showSettings(tester);
      await tap(tester, 'demoSendOnEnter');
      await tap(tester, 'demoHidePreviews');
      await tap(tester, 'demoHideEncrypted');
      expect(settings.sendOnEnter, isFalse);
      expect(settings.hidePreviews, isTrue);
      expect(profile.locked, isTrue);
      profile.setLocked(false);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(control('demoHideEncrypted')).value,
        isFalse,
      );
      final other = DemoSettings();
      addTearDown(other.dispose);
      expect(other.sendOnEnter, isTrue);
      expect(other.hidePreviews, isFalse);
    },
  );

  testWidgets(
    'Preview distinguishes contacts and strangers with independent visibility',
    (tester) async {
      await showSettings(tester);
      await tester.scrollUntilVisible(control('demoAsContact'), 180);
      await tester.pumpAndSettle();
      expect(find.text('Номер виден'), findsOneWidget);
      expect(find.text('Статус «в сети» виден'), findsOneWidget);
      await tap(tester, 'demoAsStranger');
      expect(find.text('Номер скрыт'), findsOneWidget);
      expect(find.text('Статус «в сети» скрыт'), findsOneWidget);
      await tap(tester, 'demoPhone-everyone');
      expect(find.text('Номер виден'), findsOneWidget);
      expect(find.text('Статус «в сети» скрыт'), findsOneWidget);
      await tap(tester, 'demoOnline-nobody');
      await tap(tester, 'demoPhone-nobody');
      await tap(tester, 'demoAsContact');
      expect(find.text('Номер скрыт'), findsOneWidget);
      expect(find.text('Статус «в сети» скрыт'), findsOneWidget);
      expect(control('demoOnline-everyone'), findsNothing);
    },
  );

  testWidgets('Profile editor scrolls above keyboard at 2x text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await showSettings(tester, scale: 2);
    await tap(tester, 'demoEditProfile');
    await tester.enterText(control('demoName'), 'Таня');
    tester.view.viewInsets = const FakeViewPadding(bottom: 258);
    await tester.pumpAndSettle();
    await tap(tester, 'demoSaveProfile');
    expect(settings.name, 'Таня');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(control('demoAsStranger'), 160);
    await tap(tester, 'demoAsStranger');
    expect(find.text('Номер скрыт'), findsOneWidget);
  });
}
