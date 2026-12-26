import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/forward_picker_screen.dart';
import 'package:maxim_messenger/ui/screens/incoming_share.dart';
import 'package:path/path.dart' as p;

class _Client extends Fake implements MaxClient {
  @override
  int? myProfileId = 7;
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 42, title: 'QA'),
    MaxChat(id: 43, title: 'Hidden', isHidden: true),
  ];
}

class _History extends ChatHistoryController {
  final received = <List<UploadInput>>[];
  @override
  Future<List<MaxMessage>> build(int chatId) async => [];

  @override
  Future<void> sendMedia(
    List<UploadInput> inputs, {
    required Object revision,
    String text = '',
    int? replyToId,
  }) async {
    received.add(inputs);
  }
}

void main() {
  late Directory dir;
  late File audio;
  late File pdf;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('share-test-');
    final root = p.join(dir.path, 'incoming_share', 'batch');
    audio =
        File(p.join(root, '0', 'sample.mp3'))
          ..createSync(recursive: true)
          ..writeAsStringSync('sample');
    pdf =
        File(p.join(root, '1', 'doc.pdf'))
          ..createSync(recursive: true)
          ..writeAsStringSync('doc');
  });
  tearDown(() => dir.deleteSync(recursive: true));
  List<Map<String, String>> items() => [
    {'path': audio.path},
    {'path': pdf.path},
  ];

  test(
    'Cancel cleans mobile copies only. Reject traversal and oversized batches',
    () async {
      final desktop = await IncomingBatch.parse(items());
      await desktop.release();
      expect(audio.existsSync(), isTrue);
      final other = File(p.join(dir.path, 'user.pdf'))
        ..writeAsStringSync('doc');
      await expectLater(
        IncomingBatch.parse([
          {'path': other.path},
        ], temp: dir),
        throwsFormatException,
      );
      await expectLater(
        IncomingBatch.parse([
          {'path': p.join(dir.path, 'incoming_share', '..', 'user.pdf')},
        ], temp: dir),
        throwsFormatException,
      );
      await expectLater(
        IncomingBatch.parse(List.filled(11, items().first), temp: dir),
        throwsFormatException,
      );
      final mobile = await IncomingBatch.parse(items(), temp: dir);
      await mobile.release();
      expect(audio.existsSync(), isFalse);
      expect(pdf.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
    },
  );

  testWidgets(
    'Incoming files require a recipient and explicit send, keeping audio type',
    (tester) async {
      final history = _History();
      final batch = await tester.runAsync(
        () => IncomingBatch.parse(items(), temp: dir),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(_Client()),
            chatsListProvider.overrideWith(_Chats.new),
            chatHistoryProvider.overrideWith(() => history),
            darkChatProvider(42).overrideWith(
              (_) => DarkChat(binding: () async => 'maxim_dm_v1_7_chat_42'),
            ),
          ],
          child: MaterialApp(
            home: Builder(
              builder:
                  (context) => Scaffold(
                    body: TextButton(
                      onPressed:
                          () => Navigator.push(
                            context,
                            MaterialPageRoute<MaxChat>(
                              builder:
                                  (_) => ForwardPickerScreen.share(
                                    onShare: batch!.send,
                                  ),
                            ),
                          ),
                      child: const Text('Start'),
                    ),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.text('Hidden'), findsNothing);
      for (final confirm in [false, true]) {
        await tester.tap(find.text('QA'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        for (
          int i = 0;
          i < 30 && find.text('sample.mp3').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('sample.mp3'), findsOneWidget);
        expect(find.text('doc.pdf'), findsOneWidget);
        expect(find.text('Без шифрования'), findsOneWidget);
        expect(history.received, isEmpty);
        await tester.tap(find.text(confirm ? 'Отправить (2)' : 'Отмена'));
        await tester.pumpAndSettle();
      }
      expect(history.received.single.map((e) => e.type), [
        MaxAttachType.audio,
        MaxAttachType.file,
      ]);
      await tester.runAsync(batch!.release);
      expect(audio.existsSync(), isTrue);
      expect(pdf.existsSync(), isTrue);
    },
  );
}
