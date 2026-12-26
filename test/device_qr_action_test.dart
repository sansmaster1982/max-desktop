import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/widgets/device_qr_action.dart';
import 'package:maxim_messenger/ui/screens/devices_screen.dart';

const url = 'https://max.ru/:auth/11111111-2222-4333-8444-555555555555';

class _Phone extends MaxClient {
  @override
  Object? callSession = Object();
  @override
  int myProfileId = 47;
  @override
  bool canApproveDeviceQr = true;
  @override
  String get maskedPhone => '•••• 0123';
  final events = StreamController<MaxConnectionState>.broadcast();
  @override
  Stream<MaxConnectionState> get connectionState => events.stream;
  int sent = 0;
  Completer<void>? pending;
  bool deny = false;
  bool sessionsFail = false;
  @override
  Future<Map<String, dynamic>> sessionsInfo() async {
    if (sessionsFail) throw Exception('test');
    return {
      'sessions': [
        {'info': 'Current', 'isCurrent': true},
      ],
    };
  }

  @override
  Future<void> approveDeviceQr(
    DeviceQrCode code, {
    required Object login,
    required int owner,
    required bool Function() canSend,
  }) async {
    expect(login, same(callSession));
    expect(owner, myProfileId);
    expect(canSend(), isTrue);
    expect(code.fingerprint, 'EBBB 4419');
    sent++;
    if (deny) throw DeviceQrError.refused;
    await pending?.future;
  }
}

void main() {
  late _Phone phone;
  late int refreshed;
  final start = find.text('Сканировать QR-код');
  final confirm = find.text('Разрешить вход');
  Future<void> mount(
    WidgetTester t, {
    bool full = false,
    bool fail = false,
  }) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    phone = _Phone()..sessionsFail = fail;
    refreshed = 0;
    addTearDown(phone.events.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [maxClientProvider.overrideWithValue(phone)],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home:
              full
                  ? const DevicesScreen()
                  : Scaffold(
                    body: DeviceQrAction(
                      onRefresh: () {
                        refreshed++;
                      },
                      scannerBuilder:
                          (ctx) => Scaffold(
                            body: TextButton(
                              onPressed: () {
                                Navigator.pop(ctx, DeviceQrCode.tryParse(url));
                              },
                              child: const Text('frame'),
                            ),
                          ),
                    ),
                  ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(start, findsOneWidget);
  }

  Future<void> scan(WidgetTester t) async {
    await t.tap(start);
    await t.pumpAndSettle();
    await t.tap(find.text('frame'));
    await t.pumpAndSettle();
    expect(find.textContaining('•••• 0123'), findsOneWidget);
    expect(find.text('EBBB 4419'), findsOneWidget);
    expect(find.textContaining(url), findsNothing);
    expect(confirm, findsOneWidget);
    expect(phone.sent, 0);
  }

  testWidgets('Action is visible even if the session list fails', (t) async {
    await mount(t, full: true, fail: true);
    expect(start.hitTestable(), findsOneWidget);
    phone.canApproveDeviceQr = false;
    await t.tap(start);
    await t.pumpAndSettle();
    expect(find.text('Нужен мобильный сеанс'), findsOneWidget);
    expect(find.textContaining('сохранился мобильный сеанс'), findsOneWidget);
    await t.tap(find.text('Понятно'));
    await t.pumpAndSettle();
    expect(phone.sent, 0);
  });
  testWidgets('WEB and disconnected sessions never start scanning', (t) async {
    await mount(t);
    phone.canApproveDeviceQr = false;
    await t.tap(start);
    await t.pumpAndSettle();
    expect(find.text('frame'), findsNothing);
    await t.tap(find.text('Понятно'));
    await t.pumpAndSettle();
    phone.callSession = null;
    await t.tap(start);
    await t.pumpAndSettle();
    expect(find.textContaining('Нет связи с MAX'), findsOneWidget);
    expect(find.text('frame'), findsNothing);
    expect(phone.sent, 0);
  });
  testWidgets(
    'A scan requires explicit confirmation, cancel and back never submit',
    (t) async {
      await mount(t);
      await scan(t);
      await t.tap(find.text('Отмена'));
      await t.pumpAndSettle();
      await scan(t);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(phone.sent, 0);
      expect(refreshed, 0);
    },
  );
  testWidgets(
    'A second tap cannot submit twice and success reloads devices',
    (t) async {
      await mount(t);
      await scan(t);
      phone.pending = Completer<void>();
      await t.tap(confirm);
      await t.tap(confirm);
      await t.pump();
      expect(phone.sent, 1);
      phone.pending!.complete();
      await t.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(refreshed, 1);
      expect(find.textContaining('MAX принял подтверждение'), findsOneWidget);
    },
    variant: TargetPlatformVariant.mobile(),
  );
  testWidgets('Changing identity or session while scanning cancels consent', (
    t,
  ) async {
    await mount(t);
    await t.tap(start);
    await t.pumpAndSettle();
    phone.myProfileId++;
    await t.tap(find.text('frame'));
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    await scan(t);
    phone.callSession = Object();
    phone.events.add(MaxConnectionState.connected);
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(phone.sent, 0);
  });
  testWidgets('Going inactive or waiting too long drops the scan', (t) async {
    await mount(t);
    await scan(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    await scan(t);
    await t.pump(const Duration(seconds: 46));
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(phone.sent, 0);
  });
  testWidgets('Refusal is clear on a small screen with large text', (t) async {
    await t.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => t.binding.setSurfaceSize(null));
    t.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(t);
    await scan(t);
    phone.deny = true;
    await t.ensureVisible(confirm);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(find.textContaining('MAX отклонил вход'), findsOneWidget);
    expect(phone.sent, 1);
    expect(t.takeException(), isNull);
  });
}
