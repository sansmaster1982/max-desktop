import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/repositories/auth_repository.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';

class _LoginFixture extends SessionController {
  _LoginFixture(this.flow);
  final AuthState flow;

  @override
  SessionState build() =>
      SessionState(status: SessionStatus.signedOut, authFlow: flow);

  @override
  Future<void> resetLogin() async {}
}

void main() {
  for (final device in [
    (
      platform: TargetPlatform.android,
      size: const Size(360, 800),
      keyboard: 330.0,
      scale: 2.0,
    ),
    (
      platform: TargetPlatform.iOS,
      size: const Size(320, 568),
      keyboard: 258.0,
      scale: 2.0,
    ),
    (
      platform: TargetPlatform.android,
      size: const Size(320, 576),
      keyboard: 296.0,
      scale: 1.0,
    ),
    (
      platform: TargetPlatform.android,
      size: const Size(576, 320),
      keyboard: 164.0,
      scale: 1.5,
    ),
    (
      platform: TargetPlatform.iOS,
      size: const Size(375, 667),
      keyboard: 311.0,
      scale: 1.5,
    ),
    (
      platform: TargetPlatform.iOS,
      size: const Size(812, 375),
      keyboard: 206.0,
      scale: 1.0,
    ),
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS])
      for (final scale in [1.0, 1.5, 2.0])
        (
          platform: platform,
          size: const Size(576, 320),
          keyboard: 184.0,
          scale: scale,
        ),
  ]) {
    for (final input in [
      ('phone', 'Phone', AuthState.unauthenticated),
      ('webToken', 'WebToken', AuthState.unauthenticated),
      ('smsCode', 'SmsCode', AuthState.awaitingSms),
      ('password', 'Password', AuthState.awaiting2fa),
    ]) {
      testWidgets(
        '${device.platform.name} ${device.size.width} ${device.scale}x ${device.keyboard} ${input.$1}: keyboard leaves paste and primary action visible',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = device.size;
          final top = device.keyboard == 184 ? 24.0 : 0.0;
          t.view.padding = FakeViewPadding(top: top);
          addTearDown(t.view.resetPadding);
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
          addTearDown(t.view.resetViewInsets);
          await t.pumpWidget(
            ProviderScope(
              overrides: [
                sessionProvider.overrideWith(() => _LoginFixture(input.$3)),
              ],
              child: MaterialApp(
                theme: ThemeData(
                  platform: device.platform,
                  brightness:
                      device.scale > 1 ? Brightness.dark : Brightness.light,
                ),
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(device.scale)),
                      child: child!,
                    ),
                home: const LoginScreen(),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(
            find.text('Проверить модуль звонков'),
            input.$3 == AuthState.unauthenticated
                ? findsOneWidget
                : findsNothing,
          );
          expect(find.text('Проверить доступ'), findsNothing);
          if (input.$1 == 'webToken') {
            await t.ensureVisible(find.text('По токену'));
            await t.tap(find.text('По токену'));
            await t.pumpAndSettle();
          }
          final field = find.byKey(ValueKey(input.$1));
          await t.ensureVisible(field);
          await t.showKeyboard(field);
          await t.pumpAndSettle();
          for (final fraction in [0.25, 0.7, 1.0]) {
            t.view.viewInsets = FakeViewPadding(
              bottom: device.keyboard * fraction,
            );
            await t.pump(const Duration(milliseconds: 50));
          }
          await t.pumpAndSettle();
          final submit = find.byType(FilledButton).first;
          final paste = find.byKey(ValueKey('paste${input.$2}'));
          expect(t.getRect(paste).top, greaterThanOrEqualTo(top - 0.5));
          expect(t.getRect(submit).top, greaterThanOrEqualTo(top - 0.5));
          if (top > 0) {
            expect(t.getRect(field).top, greaterThanOrEqualTo(top - 0.5));
            expect(
              t.getRect(field).bottom,
              lessThanOrEqualTo(device.size.height - device.keyboard + 0.5),
            );
            expect(
              t
                  .widget<EditableText>(find.byType(EditableText))
                  .focusNode
                  .hasFocus,
              isTrue,
            );
          }
          expect(
            t.getRect(submit).bottom,
            lessThanOrEqualTo(device.size.height - device.keyboard + 0.5),
          );
          expect(paste.hitTestable(), findsOneWidget);
          expect(submit.hitTestable(), findsOneWidget);
        },
        variant: TargetPlatformVariant(<TargetPlatform>{device.platform}),
      );
    }
  }
}
