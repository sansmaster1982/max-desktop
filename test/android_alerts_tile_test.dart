import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/widgets/android_alerts_tile.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const alerts = MethodChannel('maxim/local_alerts');
  const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final platform = TargetPlatformVariant.only(TargetPlatform.android);
  late PermissionStatus status;
  late String preference;

  setUp(() {
    calls.clear();
    status = PermissionStatus.granted;
    preference = 'off';
    messenger.setMockMethodCallHandler(alerts, (call) async {
      calls.add(call);
      return call.method == 'state' ? preference : true;
    });
    messenger.setMockMethodCallHandler(permissions, (call) async {
      calls.add(call);
      if (call.method == 'requestPermissions') {
        return {Permission.notification.value: status.index};
      }
      if (call.method == 'openAppSettings') return true;
      throw PlatformException(code: 'Unexpected permission operation');
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(alerts, null);
    messenger.setMockMethodCallHandler(permissions, null);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AndroidAlertsTile())),
    );
    await tester.pumpAndSettle();
  }

  Future<void> toggle(WidgetTester tester) async {
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
  }

  testWidgets('Opening sound settings does not opt in to alerts', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('Звук уведомлений'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method), ['state', 'soundSettings']);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  }, variant: platform);

  testWidgets('Only an explicit switch tap requests access', (tester) async {
    await mount(tester);
    expect(calls.map((c) => c.method), ['state']);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await toggle(tester);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(calls[1].arguments, [Permission.notification.value]);
    await toggle(tester);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(calls.map((c) => c.method), [
      'state',
      'requestPermissions',
      'enable',
      'disable',
    ]);
  }, variant: platform);

  testWidgets('Denied alerts cannot opt in and settings are optional', (
    tester,
  ) async {
    status = PermissionStatus.permanentlyDenied;
    await mount(tester);
    await toggle(tester);
    expect(calls.map((c) => c.method), ['state', 'requestPermissions']);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.text('Настройки Android'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'openAppSettings');
  }, variant: platform);

  testWidgets(
    'A previously enabled but blocked preference can be disabled',
    (tester) async {
      preference = 'blocked';
      await mount(tester);
      expect(find.text('Настройки Android'), findsOneWidget);
      await toggle(tester);
      expect(find.text('Настройки Android'), findsNothing);
      expect(calls.map((c) => c.method), ['state', 'disable']);
    },
    variant: platform,
  );

  testWidgets(
    'Only paused apps signal a new message and never pass its data',
    (tester) async {
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      await notifyBackgroundMessage();
      lifecycle(AppLifecycleState.inactive);
      await notifyBackgroundMessage();
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      try {
        await notifyBackgroundMessage();
      } finally {
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
      }
      await clearBackgroundAlert();
      expect(calls.map((c) => c.method), ['show', 'clear']);
      expect(calls.every((c) => c.arguments == null), isTrue);
    },
    variant: platform,
  );

  testWidgets(
    'No Android channel calls on iOS',
    (tester) async {
      await mount(tester);
      await clearBackgroundAlert();
      await notifyBackgroundMessage();
      expect(find.byType(Switch), findsNothing);
      expect(calls, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
