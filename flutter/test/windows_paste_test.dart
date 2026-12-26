import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';
import 'package:maxim_messenger/ui/widgets/windows_chat_attachments.dart';
import 'package:path/path.dart' as p;

Uint8List _dib() {
  final data = ByteData(56);
  data.setUint32(0, 40, Endian.little);
  data.setInt32(4, 2, Endian.little);
  data.setInt32(8, 2, Endian.little);
  data.setUint16(12, 1, Endian.little);
  data.setUint16(14, 24, Endian.little);
  data.setUint8(42, 255);
  return data.buffer.asUint8List();
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  const channel = MethodChannel('maxim/windows_attachments');
  test(
    'DIB conversion bounds compressed, oversized and truncated payloads',
    () {
      expect(windowsDibToBmp(_dib()).take(2), [66, 77]);
      for (final input in [
        _dib().sublist(0, 55),
        _dib()..[16] = 3,
        _dib()..[7] = 1,
        _dib()..[14] = 8,
      ]) {
        expect(() => windowsDibToBmp(input), throwsFormatException);
      }
    },
  );

  test('Drops only accept bounded selections of regular files', () async {
    final root = await Directory.systemTemp.createTemp('maxim-drop-test-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File(
      p.join(root.path, 'test.txt'),
    ).writeAsString('test');
    expect((await checkedDropFiles([file.path])).single.path, file.path);
    for (final paths in [
      [root.path],
      [r'\\server\share\blocked'],
      List.filled(21, file.path),
    ]) {
      await expectLater(checkedDropFiles(paths), throwsFormatException);
    }
  });

  testWidgets('Local drops require a review and explicit send', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final file = await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('maxim-drop-test-');
      return File(p.join(root.path, 'drop.txt')).writeAsString('synthetic');
    });
    addTearDown(() => file!.parent.delete(recursive: true));
    int sends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatInput(
            onSend: (_) async => fail('Unexpected text send'),
            onAttach: (items) async {
              expect(items.single.path, file!.path);
              sends++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> drop(int position) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('dropFiles', [position, position, file!.path]),
        ),
        (_) {},
      );
      await tester.pump();
    }

    await drop(-100);
    expect(find.text('drop.txt'), findsNothing);
    await drop(40);
    for (int i = 0; i < 40 && find.text('drop.txt').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('drop.txt'), findsOneWidget);
    expect(sends, 0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отправить (1)'));
    await tester.pumpAndSettle();
    expect(sends, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: windows);

  for (final mode in ['text', 'cancel', 'photo', 'protected']) {
    testWidgets('Ctrl+V in Windows composer: $mode', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      int reads = 0;
      int sends = 0;
      Uint8List? payload;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'pasteImage') return null;
        reads++;
        return mode == 'text' ? null : [false, _dib()];
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': 'example'};
        if (call.method == 'Clipboard.hasStrings') {
          return {'value': mode == 'text'};
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatInput(
              protected: mode == 'protected',
              onSend: (_) async => fail('Unexpected text send'),
              onAttach: (items) async {
                sends++;
                final input = items.single as ClipboardImageInput;
                expect(input.protected, mode == 'protected');
                expect(input.bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
                payload = input.bytes;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(reads, 0);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(reads, 1);
      if (mode == 'text') {
        expect(find.text('example'), findsOneWidget);
        expect(sends, 0);
      } else {
        for (
          int i = 0;
          i < 40 && find.byType(AlertDialog).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pumpAndSettle();
        }
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(sends, 0);
        await tester.tap(
          find.text(switch (mode) {
            'cancel' => 'Отмена',
            'protected' => 'Зашифровать и отправить',
            _ => 'Отправить (1)',
          }),
        );
        await tester.pumpAndSettle();
        if (mode != 'cancel') {
          for (int i = 0; i < 40 && sends == 0; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)),
            );
            await tester.pumpAndSettle();
          }
          expect(payload, everyElement(0));
        }
        expect(sends, mode == 'cancel' ? 0 : 1);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }, variant: windows);
  }
}
