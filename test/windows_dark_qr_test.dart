import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/dark_chat_bar.dart';
import 'package:maxim_messenger/ui/widgets/dark_qr_exchange.dart';
import 'package:maxim_messenger/ui/widgets/dark_qr_image.dart';
import 'package:path/path.dart' as p;
import 'package:qr_flutter/qr_flutter.dart';

// Synthetic interoperability fixture shared by dark_qr_image_test.dart.
const _packet =
    'darkmessage://chat/1/'
    'AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhvUaoqttgyOikr7zZbG18nM5Y8S8o6p-'
    'gV2CRI26zzacYfJPmA6pgUQe8lXXh7FO_2KGJ0m1TiQESQ';

Future<Uint8List> _image(List<String> codes) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  canvas.translate(48, 48);
  for (final code in codes) {
    QrPainter(
      data: code,
      version: QrVersions.auto,
      gapless: true,
    ).paint(canvas, const Size.square(416));
    canvas.translate(512, 0);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(512 * codes.length, 512);
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    picture.dispose();
    image.dispose();
  }
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  testWidgets(
    'Windows PNG import returns only a validated encrypted packet',
    (tester) async {
      await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('maxim-qr-test-');
        try {
          final file = File(p.join(root.path, 'Тест QR.png'));
          Future<String?> read(Uint8List png) async {
            await file.writeAsBytes(png);
            return readWindowsDarkQrImage(select: () async => XFile(file.path));
          }

          expect(
            await readWindowsDarkQrImage(select: () async => null),
            isNull,
          );
          expect(await read(await renderDarkQrPng(_packet)), _packet);
          await expectLater(
            read(await _image([_packet, _packet])),
            throwsFormatException,
          );
          await expectLater(
            read(await _image(['https://example.org/'])),
            throwsFormatException,
          );
          await expectLater(
            read(Uint8List(3)),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'path',
                isNot(contains('Тест QR')),
              ),
            ),
          );
        } finally {
          await root.delete(recursive: true);
        }
      });
    },
    variant: windows,
  );

  testWidgets('Windows chat offers file import and no camera', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final dark = DarkChat(binding: () async => 'dm_test');
    await tester.pump();
    addTearDown(dark.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DarkChatBar(
            dark: dark,
            chat: const MaxChat(id: 44, title: 'Тест'),
            retry: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Обмен паролем по QR'));
    await tester.pumpAndSettle();
    expect(find.text('Открыть QR-код из файла'), findsOneWidget);
    expect(find.text('Сканировать QR-код'), findsNothing);
    expect(find.text('Открыть QR из галереи'), findsNothing);
    expect(dark.enabled, isFalse);
    await tester.pumpWidget(const SizedBox());
  }, variant: windows);

  testWidgets(
    'Saving requires confirmation and hides PIN before the dialog',
    (tester) async {
      Uint8List? exported;
      bool Function()? current;
      final saving = Completer<bool>();
      await tester.pumpWidget(
        MaterialApp(
          home: DarkQrDisplay(
            packet: _packet,
            pin: '000042',
            savePng: (png, check) {
              exported = png;
              current = check;
              return saving.future;
            },
          ),
        ),
      );
      final save = find.text('Сохранить QR-код');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(exported, isNull);
      expect(find.byType(QrImageView), findsNothing);
      await tester.tap(find.text('Показать PIN'));
      await tester.pumpAndSettle();
      expect(find.text('000042'), findsOneWidget);
      final confirm = find.text('Я запомнил PIN, сохранить PNG');
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pump();
      expect(find.text('000042'), findsNothing);
      for (var i = 0; i < 50 && exported == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(exported?.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(current!(), isTrue);
      expect(find.text('000042'), findsNothing);
      expect(find.byType(QrImageView), findsNothing);
      await tester.pump(const Duration(seconds: 91));
      expect(current!(), isFalse);
      saving.complete(false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
    },
    variant: windows,
  );
}
