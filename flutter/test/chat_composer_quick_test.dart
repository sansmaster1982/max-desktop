import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';

const platforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.windows,
});

Future<void> openInput(
  WidgetTester t,
  Future<void> Function(String) send, {
  bool protected = true,
  bool enter = false,
  ValueChanged<bool>? onProtectedDraftChanged,
  ValueChanged<bool>? onTypingChanged,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(385, 650);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ChatInput(
          onSend: send,
          protected: protected,
          onProtectedDraftChanged: onProtectedDraftChanged,
          onTypingChanged: onTypingChanged,
          sendOnEnter: enter,
          onAttach: (_) async => fail('unexpected media'),
        ),
      ),
    ),
  );
}

void main() {
  final field = find.byType(TextField);
  TextEditingController controller(WidgetTester t) =>
      t.widget<TextField>(field).controller!;
  testWidgets(
    'One local preparation per protected draft, no network typing events',
    (t) async {
      final drafts = <bool>[];
      final sent = <String>[];
      await openInput(
        t,
        (text) async => sent.add(text),
        onProtectedDraftChanged: drafts.add,
        onTypingChanged: (_) => fail('protected typing was disclosed'),
      );
      for (final value in ['  ', 'п', 'пра', 'привет']) {
        await t.enterText(field, value);
        await t.pump();
      }
      expect(drafts, [true]);
      await t.tap(find.byIcon(Icons.lock));
      await t.pump();
      expect(drafts, [true], reason: 'do not cancel on send');
      expect(sent, ['привет']);
      await t.enterText(field, 'два');
      await t.enterText(field, '');
      expect(drafts, [true, true, false]);
      await t.enterText(field, 'черновик');
      await t.pumpWidget(const SizedBox());
      expect(drafts, [true, true, false, true, false]);
    },
    variant: platforms,
  );

  testWidgets('An ordinary draft never prepares a protected send', (t) async {
    await openInput(
      t,
      (_) async => fail('unexpected send'),
      protected: false,
      onProtectedDraftChanged: (_) => fail('ordinary draft'),
    );
    await t.enterText(field, 'текст');
    await t.enterText(field, '');
    await t.pumpWidget(const SizedBox());
  });
  for (final protected in [false, true]) {
    testWidgets(
      'Caret inside word, correct one letter, protected=$protected',
      (t) async {
        await openInput(
          t,
          (_) async => fail('sent while editing'),
          protected: protected,
        );
        const text = 'один\nпривет';
        await t.enterText(field, text);
        await t.pumpAndSettle();
        final editor = t.state<EditableTextState>(find.byType(EditableText));
        final render = editor.renderEditable;
        const offset = 8;
        final caret = render.getLocalRectForCaret(
          const TextPosition(offset: offset),
        );
        await t.tapAt(render.localToGlobal(caret.center));
        await t.pump();
        final c = controller(t);
        expect(c.selection.isCollapsed, isTrue);
        expect(c.selection.baseOffset, offset);
        t.testTextInput.updateEditingValue(
          c.value.replaced(
            TextRange(start: c.selection.start - 1, end: c.selection.start),
            'И',
          ),
        );
        await t.pump();
        expect(c.text, 'один\nпрИвет');
        if (protected) {
          final options = t.widget<TextField>(field);
          expect(options.enableIMEPersonalizedLearning, isFalse);
          expect(options.enableSuggestions, isFalse);
          expect(options.autocorrect, isFalse);
        }
      },
      variant: platforms,
    );
  }

  testWidgets(
    'Two taps while first is pending keep messages and identical next draft separate',
    (t) async {
      final seen = <String>[];
      final delays = [Completer<void>(), Completer<void>()];
      await openInput(t, (text) {
        seen.add(text);
        return delays[seen.length - 1].future;
      });
      final c = controller(t);
      for (final part in ['первое', 'второе']) {
        await t.enterText(field, part);
        await t.pump();
        await t.tap(find.byIcon(Icons.lock));
        expect(c.text, isEmpty);
        await t.pump();
      }
      expect(seen, ['первое', 'второе']);
      await t.enterText(field, 'второе');
      delays.first.complete();
      await t.pump();
      delays.last.complete();
      await t.pump();
      expect(c.text, 'второе');
      expect(t.testTextInput.isVisible, isTrue);
      expect(t.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets(
    'Keyboard send twice before acknowledgement keeps next draft',
    (t) async {
      final first = Completer<void>();
      final seen = <String>[];
      await openInput(
        t,
        (text) async {
          seen.add(text);
          if (seen.length == 1) await first.future;
        },
        enter: true,
        protected: false,
      );
      for (final part in ['А', 'Б']) {
        await t.enterText(field, part);
        await t.testTextInput.receiveAction(TextInputAction.send);
        expect(controller(t).text, isEmpty);
        await t.pump();
      }
      expect(seen, ['А', 'Б']);
      await t.enterText(field, 'В');
      first.complete();
      await t.pump();
      expect(controller(t).text, 'В');
    },
    variant: platforms,
  );

  testWidgets('Early failure restores empty field without concatenation', (
    t,
  ) async {
    await openInput(t, (_) async => throw StateError('no delivery'));
    await t.enterText(field, 'не ушло');
    await t.pump();
    await t.tap(find.byIcon(Icons.lock));
    await t.pump();
    expect(controller(t).text, 'не ушло');
  }, variant: platforms);

  testWidgets(
    'Failure while typing leaves draft intact and allows switching back',
    (t) async {
      final first = Completer<void>();
      await openInput(t, (_) => first.future);
      await t.enterText(field, 'предыдущее');
      await t.pump();
      await t.tap(find.byIcon(Icons.lock));
      await t.pump();
      await t.enterText(field, 'новое');
      first.completeError(StateError('test failure'));
      await t.pump();
      expect(controller(t).text, 'новое');
      for (final value in ['предыдущее', 'новое']) {
        await t.tap(find.byTooltip('Вернуть неотправленный текст'));
        await t.pump();
        expect(controller(t).text, value);
      }
      expect(t.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets(
    'Selecting protected input never exports draft by keyboard',
    (t) async {
      final writes = <Object?>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') writes.add(call.arguments);
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await openInput(t, (_) async => fail('unexpected send'));
      await t.enterText(field, 'пример');
      controller(t).selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 6,
      );
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyC);
      await t.sendKeyEvent(LogicalKeyboardKey.keyX);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(writes, isEmpty);
      expect(controller(t).text, 'пример');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  group('In-memory send queue', () {
    late DarkChat chat;
    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      chat = DarkChat(binding: () async => 'maxim_dm_v1_42_peer_87');
      await chat.ready;
    });
    tearDown(() => chat.dispose());

    test(
      'Fifo during slow acknowledgement, independent failure and next send',
      () async {
        final gate = Completer<void>();
        final calls = <String>[];
        Future<void> send(String message) => chat.queueText(
          revision: chat.revision,
          text: message,
          ordinaryOnly: false,
          deliver: (body) async {
            calls.add(body);
            if (body == '1') await gate.future;
            if (body == '2') throw StateError('interrupted');
          },
        );
        final first = send('1');
        final second = expectLater(send('2'), throwsStateError);
        final third = send('3');
        await Future<void>.delayed(Duration.zero);
        expect(calls, ['1']);
        gate.complete();
        await Future.wait([first, second, third]);
        expect(calls, ['1', '2', '3']);
      },
    );

    test(
      'Encrypted local echo is cached immediately, next queued send stops at lock',
      () async {
        await chat.configure(chat.revision, 'пример 🚚');
        final revision = chat.revision;
        final gate = Completer<void>();
        final started = Completer<String>();
        final first = chat.queueText(
          revision: revision,
          text: 'первое',
          ordinaryOnly: false,
          deliver: (body) async {
            started.complete(body);
            await gate.future;
          },
        );
        final second = expectLater(
          chat.queueText(
            revision: revision,
            text: 'второе',
            ordinaryOnly: false,
            deliver: (_) async => fail('delivered after lock'),
          ),
          throwsA(isA<DarkChatError>()),
        );
        final packet = await started.future;
        expect(packet, isNot('первое'));
        expect(
          await Future.any([
            chat.reveal(packet, revision, () => true),
            Future<String?>.delayed(Duration.zero, () => null),
          ]),
          'первое',
        );
        final pending = chat.reveal(packet, revision, () => true);
        chat.lockForBackground();
        expect(await pending, isNull);
        gate.complete();
        await Future.wait([first, second]);
      },
    );
  });
}
