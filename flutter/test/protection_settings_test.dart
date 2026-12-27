import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/device_auth.dart';
import 'package:maxim_messenger/state/device_protection.dart';
import 'package:maxim_messenger/ui/widgets/protection_settings.dart';

class _Auth implements DeviceAuth {
  DeviceAuthResult result = DeviceAuthResult.verified;
  int prompts = 0;

  @override
  Future<DeviceAuthResult> verify(String reason) async {
    prompts++;
    return result;
  }
}

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  });
  const chat = 'profile/peer';
  late _Auth auth;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    auth = _Auth();
  });

  Future<DeviceProtection> mount(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [deviceAuthProvider.overrideWithValue(auth)],
        child: MaterialApp(
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    ).read(deviceProtectionProvider);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('App lock and timeout reflect only confirmed choices', (
    tester,
  ) async {
    final state = await mount(tester, const AppLockSettingsScreen());
    final toggle = find.byKey(const ValueKey('appLockSwitch'));
    expect(state.appLock, isFalse);
    expect(auth.prompts, 0);
    expect(find.text('После сворачивания'), findsNothing);
    expect(
      find.textContaining(switch (defaultTargetPlatform) {
        TargetPlatform.windows => 'Windows Hello',
        TargetPlatform.iOS => 'Face ID',
        _ => 'Отпечаток пальца',
      }),
      findsOneWidget,
    );
    auth.result = DeviceAuthResult.canceled;
    await tap(tester, toggle);
    expect(state.appLock, isFalse);
    auth.result = DeviceAuthResult.verified;
    await tap(tester, toggle);
    expect(state.appLock, isTrue);
    expect(state.confirmResume, isFalse);
    await tap(tester, find.text('Сразу'));
    await tap(tester, find.text('Через 5 мин'));
    expect(state.timeoutSeconds, 300);
    expect(find.text('Через 5 мин'), findsOneWidget);
    auth.result = DeviceAuthResult.unavailable;
    await tap(tester, toggle);
    expect(state.appLock, isTrue);
    expect(find.text(state.error!), findsOneWidget);
    expect(auth.prompts, 4);
  }, variant: platforms);

  testWidgets(
    'A compact password dialog supports a chat exception with large text',
    (tester) async {
      final state = await mount(
        tester,
        const Scaffold(
          body: AlertDialog(
            scrollable: true,
            insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            title: Text('Dark Message'),
            content: DarkResumePreference(binding: chat),
          ),
        ),
        scale: 2,
      );
      await tap(tester, find.text('Подтверждение в этом чате'));
      await tap(tester, find.text('Всегда подтверждать'));
      expect(state.requiresResume(chat), isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets(
    'Dark Message exceptions can override either default, cancel or inherit',
    (tester) async {
      final state = await mount(
        tester,
        const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                DarkResumeSettings(),
                DarkResumePreference(binding: chat),
              ],
            ),
          ),
        ),
      );
      Future<void> choose(String option) async {
        await tap(tester, find.text('Подтверждение в этом чате'));
        await tap(
          tester,
          find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text(option),
          ),
        );
      }

      expect(state.confirmResume, isFalse);
      expect(auth.prompts, 0);
      await choose('Всегда подтверждать');
      expect(state.requiresResume(chat), isTrue);
      expect(state.requiresResume('another/peer'), isFalse);
      await choose('Отмена');
      expect(auth.prompts, 1);
      expect(state.overrideFor(chat), isTrue);
      await tap(tester, find.byKey(const ValueKey('darkResumeSwitch')));
      expect(state.confirmResume, isTrue);
      expect(state.appLock, isFalse);
      await choose('Без подтверждения');
      expect(state.requiresResume(chat), isFalse);
      expect(state.requiresResume('another/peer'), isTrue);
      auth.result = DeviceAuthResult.canceled;
      await choose('Как в настройках · Включено');
      expect(state.overrideFor(chat), isFalse);
      auth.result = DeviceAuthResult.verified;
      await choose('Как в настройках · Включено');
      expect(state.overrideFor(chat), isNull);
      expect(state.requiresResume(chat), isTrue);
      expect(auth.prompts, 5);
    },
    variant: platforms,
  );
}
