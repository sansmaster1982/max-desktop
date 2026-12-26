import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_home.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

void main() {
  for (final (platform, size, keyboard) in [
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) ...[
      (platform, const Size(320, 568), 258.0),
      (platform, const Size(568, 320), 184.0),
    ],
    (TargetPlatform.windows, const Size(1366, 768), 0.0),
  ]) {
    testWidgets('Practice chat at 2x text on ${platform.name} $size', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetViewInsets);

      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light().copyWith(platform: platform),
            builder:
                (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(2)),
                  child: child!,
                ),
            home: const DemoHome(),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(const Key('demoHome')), findsOneWidget);
      final chat = find.byKey(const Key('demoChat-1'));
      await t.scrollUntilVisible(
        chat,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      await t.tap(chat);
      await t.pumpAndSettle();

      final composer = find.byKey(const Key('demoComposer'));
      final send = find.byKey(const Key('demoSend'));
      await t.showKeyboard(composer);
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await t.pumpAndSettle();
      const draft = 'Привет! Когда встретимся в субботу?';
      await t.enterText(composer, draft);
      await t.pumpAndSettle();
      for (final control in [composer, send]) {
        expect(control.hitTestable(), findsOneWidget);
        expect(
          t.getRect(control).bottom,
          lessThanOrEqualTo(size.height - keyboard),
        );
      }
      await t.tap(send);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(composer).controller!.text, isEmpty);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(find.text(draft), findsOneWidget);
    });
  }
}
