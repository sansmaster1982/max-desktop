import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/dark_chat_bar.dart';
import 'package:maxim_messenger/ui/widgets/dark_qr_exchange.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  testWidgets(
    'Small chat defaults to saving and QR generation respects opt-out',
    (tester) async {
      tester.view.physicalSize = const Size(340, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      expect(find.text('Сканировать QR-код'), findsOneWidget);
      expect(find.text('Открыть QR из галереи'), findsOneWidget);
      await tester.tap(find.text('Создать пароль для QR'));
      await tester.pumpAndSettle();
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      final password = fields.first.controller!.text;
      expect(password, matches(RegExp(r'^[a-zA-Z0-9_-]{32}$')));
      expect(fields.last.controller!.text, password);
      expect(fields.every((field) => field.obscureText), isTrue);
      expect(dark.enabled, isFalse);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Создать пароль для QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Создать пароль для QR'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(dark.enabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Only a chat packet can become a share image', (tester) async {
    await expectLater(
      renderDarkQrPng('https://web.max.ru/login'),
      throwsFormatException,
    );
    expect(DarkChatQr.generatePassword(), isNot(DarkChatQr.generatePassword()));
  });

  testWidgets('Share requires confirmation and sends only the encrypted PNG', (
    tester,
  ) async {
    const channel = MethodChannel('maxim/dark_qr_share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final shared = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      shared.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const packet =
        'darkmessage://chat/1/'
        'AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhvUaoqttgyOikr7zZbG18nM5Y8S8o6p-'
        'gV2CRI26zzacYfJPmA6pgUQe8lXXh7FO_2KGJ0m1TiQESQ';
    await tester.pumpWidget(
      const MaterialApp(home: DarkQrDisplay(packet: packet, pin: '000042')),
    );
    await tester.ensureVisible(find.text('Поделиться QR-кодом'));
    await tester.tap(find.text('Поделиться QR-кодом'));
    await tester.pumpAndSettle();
    expect(shared, isEmpty);
    expect(find.byType(QrImageView), findsNothing);
    await tester.tap(find.text('Показать PIN'));
    await tester.pumpAndSettle();
    expect(find.text('000042'), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing);
    final send = find.text('Я запомнил PIN, выбрать получателя');
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pump();
    expect(find.text('000042'), findsNothing);
    for (var i = 0; i < 40 && shared.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(shared.single.method, 'sharePng');
    final image = shared.single.arguments as Uint8List;
    expect(image.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(ByteData.sublistView(image).getUint32(16), 1024);
    expect(ByteData.sublistView(image).getUint32(20), 1024);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'Encrypted QR and PIN are not shown together, closes after 90 seconds',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder:
                (context) => TextButton(
                  onPressed:
                      () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder:
                              (_) => const DarkQrDisplay(
                                packet: 'test',
                                pin: '000012',
                              ),
                        ),
                      ),
                  child: const Text('Обмен'),
                ),
          ),
        ),
      );
      await tester.tap(find.text('Обмен'));
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('000012'), findsNothing);
      await tester.tap(find.text('Показать PIN'));
      await tester.pump();
      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('000012'), findsOneWidget);
      await tester.pump(const Duration(seconds: 9));
      expect(find.text('000012'), findsNothing);
      expect(find.byType(QrImageView), findsOneWidget);
      await tester.pump(const Duration(seconds: 82));
      await tester.pumpAndSettle();
      expect(find.byType(DarkQrDisplay), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
