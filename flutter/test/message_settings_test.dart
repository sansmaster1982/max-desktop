import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/message_settings.dart';
import 'package:maxim_messenger/ui/screens/message_settings_screen.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('local settings restore after leaving the app', (t) async {
    Future<void> open() async {
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: const MaterialApp(home: MessageSettingsScreen()),
        ),
      );
      await t.pumpAndSettle();
    }

    List<bool> values() =>
        t
            .widgetList<SwitchListTile>(find.byType(SwitchListTile))
            .map((tile) => tile.value)
            .toList();
    await open();
    expect(values(), [false, true]);
    await t.tap(find.text('Отправка по вводу'));
    await t.pumpAndSettle();
    await t.tap(find.text('Показывать, что я печатаю'));
    await t.pumpAndSettle();
    expect(values(), [true, false]);
    await open();
    expect(values(), [true, false]);
  });

  test('restoration and queued writes cannot undo the last choice', () async {
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    final option = scope.read(showTypingProvider.notifier);
    expect(scope.read(showTypingProvider), isFalse);
    await Future.wait([option.setEnabled(true), option.setEnabled(false)]);
    expect(scope.read(showTypingProvider), isFalse);
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    restored.read(showTypingProvider);
    await Future<void>.delayed(Duration.zero);
    expect(restored.read(showTypingProvider), isFalse);
  });

  Widget input({
    required Future<void> Function(String) send,
    bool enter = false,
    bool protected = false,
    ValueChanged<bool>? typing,
  }) => MaterialApp(
    home: Scaffold(
      body: ChatInput(
        onSend: send,
        sendOnEnter: enter,
        protected: protected,
        onTypingChanged: typing,
      ),
    ),
  );

  testWidgets(
    'Windows restores an explicit Ctrl+Enter choice after restart',
    (t) async {
      final scope = ProviderContainer();
      addTearDown(scope.dispose);
      final settings = scope.read(sendOnEnterProvider.notifier);
      await t.pump();
      expect(scope.read(sendOnEnterProvider), isTrue);
      expect(await settings.setEnabled(false), isTrue);
      final restored = ProviderContainer();
      addTearDown(restored.dispose);
      restored.read(sendOnEnterProvider);
      await t.pump();
      expect(restored.read(sendOnEnterProvider), isFalse);
      final sent = <String>[];
      await t.pumpWidget(
        input(
          send: (text) async => sent.add(text),
          enter: restored.read(sendOnEnterProvider),
        ),
      );
      await t.enterText(find.byType(TextField), 'проверка');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sent, isEmpty);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(sent, ['проверка']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Windows Enter lets the IME finish composition without sending',
    (t) async {
      final sent = <String>[];
      await t.pumpWidget(
        input(
          send: (text) async => sent.add(text),
          enter: true,
          protected: true,
        ),
      );
      final field = find.byType(TextField);
      await t.enterText(field, 'текст');
      final ctrl = t.widget<TextField>(field).controller!;
      ctrl.value = ctrl.value.copyWith(
        composing: const TextRange(start: 0, end: 5),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(sent, isEmpty);
      expect(ctrl.text, 'текст');
      ctrl.clearComposing();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(sent, ['текст']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'default Enter keeps multiline draft and send button still works',
    (t) async {
      final sent = <String>[];
      await t.pumpWidget(input(send: (text) async => sent.add(text)));
      final field = find.byType(TextField);
      expect(
        t.widget<TextField>(field).textInputAction,
        TextInputAction.newline,
      );
      await t.enterText(field, 'one\ntwo');
      await t.testTextInput.receiveAction(TextInputAction.newline);
      await t.pump();
      expect(sent, isEmpty);
      await t.tap(find.byIcon(Icons.send));
      await t.pump();
      expect(sent, ['one\ntwo']);
    },
  );

  testWidgets(
    'IME sends once via existing callback and preserves a new draft',
    (t) async {
      final sent = <String>[];
      final finish = Completer<void>();
      await t.pumpWidget(
        input(
          enter: true,
          send: (text) async {
            sent.add(text);
            await finish.future;
          },
        ),
      );
      final field = find.byType(TextField);
      expect(t.widget<TextField>(field).textInputAction, TextInputAction.send);
      await t.enterText(field, 'first');
      await t.testTextInput.receiveAction(TextInputAction.send);
      await t.testTextInput.receiveAction(TextInputAction.send);
      expect(sent, ['first']);
      await t.enterText(field, 'second');
      finish.complete();
      await t.pump();
      expect(find.text('second'), findsOneWidget);
      await t.tap(find.byIcon(Icons.send));
      await t.pump();
      expect(sent, ['first', 'second']);
    },
  );

  testWidgets('hardware Enter and IME respect protected mode and blank text', (
    t,
  ) async {
    final sent = <String>[];
    final events = <bool>[];
    await t.pumpWidget(
      input(
        enter: true,
        protected: true,
        send: (text) async => sent.add(text),
        typing: events.add,
      ),
    );
    final field = find.byType(TextField);
    await t.enterText(field, '  ');
    await t.testTextInput.receiveAction(TextInputAction.send);
    expect(sent, isEmpty);
    await t.enterText(field, 'first');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(sent, ['first']);
    await t.enterText(field, 'second');
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    expect(sent, ['first', 'second']);
    expect(events, isEmpty);
  });

  testWidgets('disabling typing stops periodic events and keeps draft', (
    t,
  ) async {
    final events = <bool>[];
    Future<void> send(String text) async {}
    await t.pumpWidget(input(send: send, typing: events.add));
    await t.enterText(find.byType(TextField), 'private');
    await t.pump(const Duration(seconds: 4));
    expect(events, [true, true]);
    await t.pumpWidget(input(send: send));
    await t.pump(const Duration(seconds: 9));
    expect(find.text('private'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'edit');
    await t.tap(find.byIcon(Icons.send));
    await t.pump();
    expect(events, [true, true]);
  });
}
