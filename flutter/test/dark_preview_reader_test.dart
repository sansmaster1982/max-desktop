import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/dark_reader.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:maxim_messenger/ui/widgets/message_bubble.dart';

class _PausedChat extends ChangeNotifier implements DarkChat {
  @override
  final revision = Object();
  @override
  bool get enabled => false;
  @override
  bool get unlocked => false;
  @override
  bool get writable => true;
  @override
  bool canResume = true;
  @override
  bool current(Object revision) => identical(revision, this.revision);
  @override
  int? voiceDuration(String? name) => null;

  final packets = <String>[];
  final paths = <String>[];
  final textResult = Completer<String?>();
  bool Function()? activeReader;
  RevealedFile? file;

  @override
  Future<String?> previewSavedText(
    String packet,
    Object revision,
    bool Function() active,
  ) {
    expect(current(revision), isTrue);
    expect(active(), isTrue);
    activeReader = active;
    packets.add(packet);
    return textResult.future;
  }

  @override
  Future<RevealedFile?> previewSavedFile(
    String path,
    Object revision,
    bool Function() active,
  ) async {
    expect(current(revision), isTrue);
    expect(active(), isTrue);
    paths.add(path);
    return file;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _mount(WidgetTester tester, _PausedChat chat, {File? file}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder:
                (context) => Column(
                  children: [
                    for (final packet in ['first', 'second'])
                      TextButton(
                        onPressed:
                            () => showDarkReader(
                              context,
                              dark: chat,
                              packet: packet,
                            ),
                        child: Text(packet),
                      ),
                    if (file != null)
                      DarkAttachment(
                        dark: chat,
                        attach: MaxAttach(
                          type: MaxAttachType.file,
                          fileName: 'item.darkm',
                          localPath: file.path,
                        ),
                        chatId: 1,
                        messageId: 2,
                      ),
                  ],
                ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _tapText(WidgetTester tester, [String label = 'first']) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _tapFile(WidgetTester tester) async {
  await tester.tap(find.text('Открыть .darkm'));
  // DarkAttachment checks the local file asynchronously before opening.
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(AlertDialog).evaluate().isNotEmpty) break;
  }
  await tester.pumpAndSettle();
}

void _expectPassword() {
  final input = find.byType(TextField);
  expect(input, findsOneWidget);
  expect((input.evaluate().single.widget as TextField).obscureText, isTrue);
  expect(find.text('Открыть'), findsOneWidget);
}

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  });

  testWidgets('Tap a locked bubble to read only it without the menu', (
    tester,
  ) async {
    final chat = _PausedChat()..textResult.complete('one item');
    final packets = ['AQE${"A" * 64}', 'AQE${"B" * 64}'];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final packet in packets)
                MessageBubble(
                  dark: chat,
                  message: MaxMessage(
                    chatId: 1,
                    timeMs: 2000,
                    text: packet,
                    direction: MessageDirection.incoming,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('🔒 Dark Message'), findsNWidgets(2));
    await tester.tap(find.text('🔒 Dark Message').last);
    await tester.pumpAndSettle();
    expect(chat.packets, [packets.last]);
    expect(find.text('one item'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.text('one item'), findsNothing);
    expect(find.text('🔒 Dark Message'), findsNWidgets(2));
  }, variant: platforms);

  testWidgets('A preview authorizes only the selected message once', (
    tester,
  ) async {
    final chat = _PausedChat();
    await _mount(tester, chat);
    await _tapText(tester, 'second');
    expect(chat.packets, ['second']);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('private text'), findsNothing);
    chat.textResult.complete('private text');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('private text'),
      ),
      findsOneWidget,
    );
    await _tapText(tester, 'Закрыть');
    await tester.pumpAndSettle();
    expect(find.text('private text'), findsNothing);
    expect(chat.activeReader!(), isFalse);
    await _tapText(tester, 'second');
    await tester.pumpAndSettle();
    expect(chat.packets, ['second', 'second']);
    expect(chat.enabled, isFalse);
    expect(chat.unlocked, isFalse);
  }, variant: platforms);

  for (final saved in [true, false]) {
    testWidgets(
      saved
          ? 'Canceled device check falls back to a masked password'
          : 'No saved password goes straight to manual entry',
      (tester) async {
        final chat = _PausedChat()..canResume = saved;
        await _mount(tester, chat);
        await _tapText(tester);
        if (saved) {
          expect(find.byType(TextField), findsNothing);
          chat.textResult.complete(null);
        }
        await tester.pumpAndSettle();
        expect(chat.packets, saved ? ['first'] : isEmpty);
        _expectPassword();
        expect(
          find.text('Проверьте пароль и целостность сообщения.'),
          findsNothing,
        );
      },
      variant: platforms,
    );
  }

  testWidgets(
    'Late approval cannot reveal text after closing the reader',
    (tester) async {
      final chat = _PausedChat();
      await _mount(tester, chat);
      await _tapText(tester);
      expect(chat.packets, ['first']);
      await _tapText(tester, 'Закрыть');
      await tester.pumpAndSettle();
      expect(chat.activeReader!(), isFalse);
      chat.textResult.complete('late text');
      await tester.pumpAndSettle();
      expect(find.text('late text'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets('A background round trip clears the one-message preview', (
    tester,
  ) async {
    final chat = _PausedChat()..textResult.complete('private text');
    await _mount(tester, chat);
    await _tapText(tester);
    await tester.pumpAndSettle();
    expect(find.text('private text'), findsOneWidget);
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.paused);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('private text'), findsNothing);
    expect(chat.packets, ['first']);
  }, variant: platforms);

  testWidgets('A file preview is cleared and asks again when reopened', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('maxim-item-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final input = File('${dir.path}/item.darkm')..writeAsBytesSync([1]);
    final bytes = Uint8List.fromList(utf8.encode('file contents'));
    final chat = _PausedChat()..file = (name: 'note.txt', data: bytes);
    await _mount(tester, chat, file: input);
    await _tapFile(tester);
    expect(chat.paths, [input.path]);
    expect(find.byType(TextField), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('file contents'),
      ),
      findsOneWidget,
    );
    await _tapText(tester, 'Закрыть');
    await tester.pumpAndSettle();
    expect(find.text('file contents'), findsNothing);
    expect(bytes, everyElement(0));
    chat.file = null;
    await _tapFile(tester);
    expect(chat.paths, [input.path, input.path]);
    _expectPassword();
    expect(chat.packets, isEmpty);
    expect(dir.listSync(), hasLength(1));
  }, variant: platforms);
}
