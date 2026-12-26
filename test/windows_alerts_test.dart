import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/windows_alerts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows taskbar alerts require a saved opt-in', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final settings = ProviderContainer();
    addTearDown(settings.dispose);
    expect(settings.read(windowsAlertsProvider), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(settings.read(windowsAlertsProvider), isFalse);
    expect(
      await settings.read(windowsAlertsProvider.notifier).setEnabled(true),
      isTrue,
    );
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    expect(restored.read(windowsAlertsProvider), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(restored.read(windowsAlertsProvider), isTrue);
    expect(
      await restored.read(windowsAlertsProvider.notifier).setEnabled(false),
      isTrue,
    );
    expect(restored.read(windowsAlertsProvider), isFalse);
  });

  test(
    'Banner, sound and text consent restore only for the same profile',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = ProviderContainer();
      addTearDown(settings.dispose);
      final profile = windowsNotificationsProvider(7);
      expect(settings.read(profile).banner, isFalse);
      expect(
        await settings
            .read(profile.notifier)
            .save(
              const WindowsNotifications(
                banner: true,
                sound: true,
                preview: true,
              ),
            ),
        isTrue,
      );
      final restored = ProviderContainer();
      addTearDown(restored.dispose);
      expect(restored.read(profile).showText, isFalse);
      final other = windowsNotificationsProvider(8);
      restored.read(other);
      await Future<void>.delayed(Duration.zero);
      expect(restored.read(profile).showText, isTrue);
      expect(restored.read(profile).sound, isTrue);
      expect(restored.read(other).banner, isFalse);
      expect(restored.read(other).sound, isFalse);
      await restored
          .read(profile.notifier)
          .save(restored.read(profile).copyWith(banner: false));
      expect(restored.read(profile).preview, isFalse);
      expect(restored.read(profile).sound, isTrue);
      expect(restored.read(profile).copyWith(banner: true).showText, isFalse);
    },
  );

  testWidgets(
    'Native channel receives text only with both opt-ins in background',
    (tester) async {
      const channel = MethodChannel('maxim/local_alerts');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      const options = WindowsNotifications(
        banner: true,
        sound: true,
        preview: true,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await signalWindowsMessage(
        enabled: false,
        options: options,
        preview: 'hidden',
      );
      expect(calls, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await signalWindowsMessage(
        enabled: false,
        options: options.copyWith(preview: false),
        preview: 'hidden',
      );
      await signalWindowsMessage(enabled: true, options: options);
      await signalWindowsMessage(
        enabled: true,
        options: options,
        preview: 'visible',
      );
      await signalWindowsMessage(
        enabled: false,
        options: options.copyWith(banner: false),
        preview: 'hidden',
      );
      expect(calls.map((call) => call.arguments), [
        {'flash': false, 'sound': true, 'body': 'Новое сообщение'},
        {'flash': true, 'sound': true, 'body': 'Новое сообщение'},
        {'flash': true, 'sound': true, 'body': 'visible'},
        {'flash': false, 'sound': true},
      ]);
    },
  );

  testWidgets(
    'Taskbar receives no data and only flashes while inactive or hidden',
    (tester) async {
      const channel = MethodChannel('maxim/local_alerts');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await signalWindowsMessage(enabled: true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await signalWindowsMessage(enabled: false);
      expect(calls, isEmpty);
      await signalWindowsMessage(enabled: true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await signalWindowsMessage(enabled: true);
      await clearWindowsAlert();
      expect(calls.map((call) => call.method), ['show', 'show', 'clear']);
      expect(calls.map((call) => call.arguments), everyElement(isNull));
    },
  );
}
