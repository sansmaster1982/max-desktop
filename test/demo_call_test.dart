import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_call.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
  final camera = find.byKey(const Key('demoTestCamera'));
  final mic = find.byKey(const Key('demoTestMicrophone'));
  final stop = find.byKey(const Key('demoTestStop'));
  final events = <String>[];
  final requests = <int>[];
  final channels = <MethodChannel>[];
  late FutureOr<PermissionStatus> result;

  setUp(() {
    result = PermissionStatus.granted;
    bus.setMockMethodCallHandler(permissions, (call) async {
      expect(call.method, 'requestPermissions');
      final permission = (call.arguments as List).single as int;
      requests.add(permission);
      return {permission: (await result).index};
    });
    bus.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method != 'create') return null;
      expect(call.arguments['viewType'], 'maxim/demo_call');
      final channel = MethodChannel("maxim/demo_call/${call.arguments['id']}");
      channels.add(channel);
      bus.setMockMethodCallHandler(channel, (call) async {
        events.add(
          call.method == 'start' ? call.arguments as String : call.method,
        );
        return call.method == 'start' ? true : null;
      });
      return 1;
    });
  });

  tearDown(() {
    bus.setMockMethodCallHandler(permissions, null);
    bus.setMockMethodCallHandler(SystemChannels.platform_views, null);
    for (final channel in channels) {
      bus.setMockMethodCallHandler(channel, null);
    }
    requests.clear();
    events.clear();
    channels.clear();
  });

  Future<void> open(WidgetTester t, {double scale = 1}) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: const DemoCallScreen(),
      ),
    );
    await t.pumpAndSettle();
    expect(requests, isEmpty);
    expect(channels, isEmpty);
  }

  Future<void> press(WidgetTester t, Finder button) async {
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  Future<void> status(WidgetTester t, String value) async {
    final channel = channels.last;
    await bus.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('status', value)),
      (_) {},
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'Android requests only the selected device, denial creates no view',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      result = Future.value(PermissionStatus.denied);
      await open(t, scale: 2);
      await press(t, camera);
      expect(find.textContaining('Нет доступа к камере'), findsOneWidget);
      await press(t, mic);
      expect(find.textContaining('Нет доступа к микрофону'), findsOneWidget);
      expect(requests, [Permission.camera.value, Permission.microphone.value]);
      expect(channels, isEmpty);
    },
  );

  testWidgets('A canceled permission request cannot start a test later', (
    t,
  ) async {
    final grant = Completer<PermissionStatus>();
    result = grant.future;
    await open(t);
    await press(t, mic);
    await press(t, stop);
    grant.complete(PermissionStatus.granted);
    await t.pumpAndSettle();
    expect(channels, isEmpty);
    expect(mic, findsOneWidget);
  });

  testWidgets(
    'Wait for focus after grant, stop camera once in background and never restart',
    (t) async {
      final grant = Completer<PermissionStatus>();
      result = grant.future;
      await open(t);
      await press(t, camera);
      final lifecycle = t.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      grant.complete(PermissionStatus.granted);
      await t.pump();
      expect(events, isEmpty);
      lifecycle(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(events, ['camera']);
      await status(t, 'preview');
      expect(find.textContaining('Камера включена'), findsOneWidget);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(events, ['camera', 'stop']);
      expect(camera, findsOneWidget);
    },
  );

  testWidgets('No simulated recording or playback when the renderer fails', (
    t,
  ) async {
    await open(t);
    await press(t, mic);
    expect(events, ['microphone']);
    expect(find.textContaining('Идёт запись'), findsNothing);
    await status(t, 'failed');
    expect(find.textContaining('Не удалось проверить звук'), findsOneWidget);
    expect(events, ['microphone', 'stop']);
    await press(t, mic);
    await status(t, 'recording');
    expect(find.textContaining('Идёт запись'), findsOneWidget);
    await status(t, 'playing');
    expect(find.text('Воспроизведение записи'), findsOneWidget);
    await status(t, 'finished');
    expect(find.textContaining('Вы слышали свой голос'), findsOneWidget);
    expect(events, ['microphone', 'stop', 'microphone', 'stop']);
  });

  testWidgets(
    'A stalled test, explicit stop and leaving the route all release the view',
    (t) async {
      await open(t);
      await press(t, mic);
      await t.pump(const Duration(seconds: 16));
      await t.pumpAndSettle();
      await press(t, camera);
      await status(t, 'preview');
      await press(t, stop);
      await press(t, mic);
      await status(t, 'recording');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      expect(events, [
        'microphone',
        'stop',
        'camera',
        'stop',
        'microphone',
        'stop',
      ]);
    },
  );
}
