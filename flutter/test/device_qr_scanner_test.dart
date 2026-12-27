import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/ui/widgets/dark_qr_exchange.dart';
import 'package:maxim_messenger/ui/widgets/device_qr_scanner.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

const _link = 'https://max.ru/:auth/11111111-2222-4333-8444-555555555555';
Barcode _qr(String? raw) =>
    Barcode(format: BarcodeFormat.qrCode, rawValue: raw);

class _Camera extends MobileScannerPlatform {
  final frames = StreamController<BarcodeCapture?>.broadcast();
  MobileScannerErrorCode? failure;
  Completer<void>? permission;
  int starts = 0;
  int stops = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => frames.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    starts++;
    await permission?.future;
    if (failure != null) {
      throw MobileScannerException(
        errorCode: failure!,
        errorDetails: const MobileScannerErrorDetails(message: _link),
      );
    }
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(640, 480),
    );
  }

  @override
  Widget buildCameraView() => const Text('Preview');
  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  late _Camera camera;
  late List<DeviceQrCode?> results;

  Future<void> open(
    WidgetTester t, {
    Size size = const Size(320, 568),
    ValueNotifier<bool>? visible,
    Widget scanner = const DeviceQrScanner(),
  }) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final real = MobileScannerPlatform.instance;
    results = [];
    camera = _Camera();
    MobileScannerPlatform.instance = camera;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(() async {
      t.view.resetDevicePixelRatio();
      t.view.resetPhysicalSize();
      MobileScannerPlatform.instance = real;
      await camera.frames.close();
    });
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder:
            visible == null
                ? null
                : (_, child) => ValueListenableBuilder(
                  valueListenable: visible,
                  builder:
                      (_, show, _) => Offstage(
                        offstage: !show,
                        child: TickerMode(enabled: show, child: child!),
                      ),
                ),
        home: const Scaffold(body: Text('Devices')),
      ),
    );
    Navigator.of(t.element(find.text('Devices', skipOffstage: false)))
        .push<DeviceQrCode>(MaterialPageRoute(builder: (_) => scanner))
        .then(results.add);
  }

  for (final screen in [const DeviceQrScanner(), const DarkQrScanner()]) {
    testWidgets('${screen.runtimeType} stays off until the app is visible', (
      t,
    ) async {
      final visible = ValueNotifier(false);
      addTearDown(visible.dispose);
      await open(t, visible: visible, scanner: screen);
      await t.pumpAndSettle();
      expect(camera.starts, 0);
      visible.value = true;
      await t.pumpAndSettle();
      expect(camera.starts, 1);
      final detect =
          t.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!;
      // Mobile platforms may not render a single frame until after resume.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      visible.value = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(camera.stops, 1);
      expect(camera.starts, 1);
      detect(BarcodeCapture(barcodes: [_qr(_link)]));
      await t.pumpAndSettle();
      expect(results, isEmpty);
      visible.value = true;
      await t.pumpAndSettle();
      expect(camera.starts, 2);
      expect(find.text('Preview'), findsOneWidget);
      expect(find.text('Нужен QR-код пароля из Dark Message.'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      expect(camera.stops, 2);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'Only a single login QR can return a candidate, once per scanner',
    (t) async {
      await open(t);
      await t.pumpAndSettle();
      expect(find.text('Сканировать QR-код'), findsOneWidget);
      expect(find.textContaining('доступ к вашим чатам'), findsOneWidget);
      final other = Barcode(format: BarcodeFormat.code128, rawValue: _link);
      for (final labels in <List<Barcode>>[
        [],
        [_qr(null)],
        [other],
        [_qr('https://example.invalid/')],
        [_qr('darkmessage://chat/1/test')],
        [_qr(_link), other],
        [_qr(_link), _qr(_link)],
      ]) {
        camera.frames.add(BarcodeCapture(barcodes: labels));
        await t.pumpAndSettle();
        expect(results, isEmpty);
        expect(find.textContaining(_link), findsNothing);
      }
      expect(find.textContaining('только один QR-код'), findsOneWidget);
      final frame = BarcodeCapture(barcodes: [_qr(_link)]);
      final onDetect =
          t.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!;
      onDetect(frame);
      onDetect(frame);
      await t.pumpAndSettle();
      expect(results.single, isA<DeviceQrCode>());
      expect(find.text('Devices'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'The system permission prompt does not cancel or restart scanning',
    (t) async {
      await open(t, size: const Size(568, 320));
      final prompt = camera.permission = Completer<void>();
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      prompt.complete();
      await t.pumpAndSettle();
      expect(find.text('Preview'), findsNothing);
      final frame = BarcodeCapture(barcodes: [_qr(_link)]);
      camera.frames.add(frame);
      await t.pumpAndSettle();
      expect(results, isEmpty);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('Preview'), findsOneWidget);
      expect(camera.starts, 1);
      camera.frames.add(frame);
      await t.pumpAndSettle();
      expect(results.single, isA<DeviceQrCode>());
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Inactive and covered routes ignore late frames', (t) async {
    await open(t);
    await t.pumpAndSettle();
    final frame = BarcodeCapture(barcodes: [_qr(_link)]);
    final scanner = find.byType(MobileScanner);
    final detect = t.widget<MobileScanner>(scanner).onDetect!;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    detect(frame);
    await t.pumpAndSettle();
    expect(camera.stops, 1);
    expect(results, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    final nav = Navigator.of(t.element(scanner));
    unawaited(
      nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await t.pumpAndSettle();
    detect(frame);
    expect(results, isEmpty);
    nav.pop();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(results.single, isNull);
    detect(frame);
    expect(t.takeException(), isNull);
  });

  for (final reason in [
    MobileScannerErrorCode.permissionDenied,
    MobileScannerErrorCode.genericError,
  ]) {
    testWidgets('Camera failure is safe and cancellable ($reason)', (t) async {
      await open(t);
      camera.failure = reason;
      await t.pumpAndSettle();
      expect(
        find.textContaining(
          reason == MobileScannerErrorCode.permissionDenied
              ? 'Разрешите MAXIM доступ к камере'
              : 'Камера недоступна',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_link), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(results.single, isNull);
      expect(t.takeException(), isNull);
    });
  }
}
