import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/dark_chat_bar.dart';

const _binding = 'maxim_dm_v1_42_peer_77';

class _CountingChat extends DarkChat {
  _CountingChat({required super.binding, super.authorizeResume});

  int attempts = 0;
  late Future<void> pending;
  late Future<void> saving;

  @override
  Future<void> configure(
    Object revision,
    String? phrase, {
    bool remember = false,
  }) {
    return saving = super.configure(revision, phrase, remember: remember);
  }

  @override
  Future<void> resumeEncryption(Object revision) {
    attempts++;
    return pending = super.resumeEncryption(revision);
  }

  @override
  Future<void> resumeWithPassword(Object revision, String password) {
    return pending = super.resumeWithPassword(revision, password);
  }
}

Widget _screen(DarkChat dark, {bool compact = false}) => MaterialApp(
  home: Scaffold(
    body: ListenableBuilder(
      listenable: dark,
      builder:
          (_, _) => DarkChatBar(
            dark: dark,
            chat: const MaxChat(id: 55, title: 'Тест'),
            retry: () {},
            compact: compact,
          ),
    ),
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final viaSettings in [false, true]) {
    testWidgets(
      'Only the current chat password resumes after canceling device auth '
      'via ${viaSettings ? "settings" : "the switch"}',
      (tester) async {
        const password = 'test chat password';
        final initial = DarkChat(binding: () async => _binding);
        addTearDown(initial.dispose);
        await initial.ready;
        await tester.runAsync(
          () => initial.configure(initial.revision, password),
        );
        final fingerprint = initial.fingerprint;
        await initial.configure(initial.revision, null, remember: true);
        var prompts = 0;
        final chat = _CountingChat(
          binding: () async => _binding,
          authorizeResume: (_) async {
            prompts++;
            return false;
          },
        );
        addTearDown(chat.dispose);
        await chat.ready;
        await tester.pumpWidget(ProviderScope(child: _screen(chat)));
        if (viaSettings) {
          await tester.tap(find.text('Шифрование выключено'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Включить с сохранённым паролем'));
        } else {
          await tester.tap(find.byType(Switch));
        }
        await tester.pumpAndSettle();
        expect(prompts, 1);
        expect(chat.canResume, isTrue);
        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('Пароль чата'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).obscureText,
          isTrue,
        );
        expect(find.text('Создать пароль для QR'), findsNothing);

        Future<void> enter(String value, {bool correct = false}) async {
          await tester.enterText(find.byType(TextField), value);
          final button = find.widgetWithText(FilledButton, 'Включить');
          await tester.ensureVisible(button);
          final submit = tester.widget<FilledButton>(button).onPressed!;
          await tester.runAsync(() async {
            submit();
            if (correct) {
              await chat.pending;
            } else {
              await expectLater(chat.pending, throwsA(isA<DarkChatError>()));
            }
          });
          await tester.pumpAndSettle();
        }

        await enter('wrong');
        expect(
          find.text('Неверный пароль или повреждены настройки.'),
          findsOneWidget,
        );
        expect(chat.canResume, isTrue);
        expect(chat.unlocked, isFalse);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        await enter(password, correct: true);
        expect(chat.fingerprint, fingerprint);
        expect(chat.remembered, isTrue);
        expect(chat.unlocked, isTrue);
        expect(prompts, 1);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Шифрование включено'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );
  }

  testWidgets(
    'First switch-off defaults to keeping an unsaved generated password',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(350, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final chat = _CountingChat(binding: () async => _binding);
      addTearDown(chat.dispose);
      await chat.ready;
      await tester.runAsync(() async {
        await chat.configure(chat.revision, DarkChatQr.generatePassword());
      });
      final fingerprint = chat.fingerprint;
      await tester.pumpWidget(_screen(chat));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(chat.remembered, isFalse);
      await tester.tap(find.text('Выключить и сохранить пароль'));
      await tester.pumpAndSettle();
      expect(chat.enabled, isFalse);
      expect(chat.canResume, isTrue);
      final toggle = tester.widget<Switch>(find.byType(Switch)).onChanged!;
      await tester.runAsync(() async {
        toggle(true);
        await chat.pending;
      });
      await tester.pumpAndSettle();
      expect(chat.fingerprint, fingerprint);
      expect(chat.remembered, isTrue);
      expect(chat.attempts, 1);
      expect(find.byType(TextField), findsNothing);
      const lock = 'Заблокировать и забыть пароль';
      expect(find.byTooltip(lock), findsOneWidget);
      await tester.tap(find.text('Шифрование включено'));
      await tester.pumpAndSettle();
      expect(find.text(lock), findsOneWidget);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(_screen(chat, compact: true));
      for (final width in [340.0, 240.0, 180.0, 160.0, 124.0]) {
        await tester.binding.setSurfaceSize(Size(width, 320));
        await tester.pumpAndSettle();
        expect(find.byTooltip(lock).hitTestable(), findsOneWidget);
        expect(find.byType(Switch).hitTestable(), findsOneWidget);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byTooltip(lock));
      await tester.pumpAndSettle();
      expect(chat.enabled, isTrue);
      expect(chat.unlocked, isFalse);
      expect(chat.remembered, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  testWidgets('Entry saves by default, explicit opt-out survives settings', (
    tester,
  ) async {
    final dark = _CountingChat(binding: () async => _binding);
    addTearDown(dark.dispose);
    await dark.ready;
    await tester.pumpWidget(_screen(dark));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    for (final field in [
      find.byType(TextField).first,
      find.byType(TextField).last,
    ]) {
      await tester.enterText(field, 'test phrase for switch');
    }
    final submit =
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Включить'))
            .onPressed!;
    await tester.runAsync(() async {
      submit();
      await dark.saving;
    });
    await tester.pumpAndSettle();
    expect(dark.remembered, isTrue);
    expect(dark.unlocked, isTrue);
    await tester.tap(find.text('Шифрование включено'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(dark.remembered, isFalse);
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Заблокировать'), findsOneWidget);
    expect(find.byTooltip('Заблокировать и забыть пароль'), findsNothing);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tester.tap(find.text('Выключить без сохранения'));
    await tester.pumpAndSettle();
    expect(dark.canResume, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'One explicit switch restores the same password after reopening',
    (tester) async {
      final first = DarkChat(binding: () async => _binding);
      addTearDown(first.dispose);
      await first.ready;
      await tester.runAsync(() async {
        await first.configure(
          first.revision,
          'shared test phrase',
          remember: true,
        );
      });
      final code = first.fingerprint;
      await tester.pumpWidget(_screen(first));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(first.enabled, isTrue);
      expect(find.text('Оставить пароль на этом устройстве'), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(
        find.text('Шифрование можно будет включить одним нажатием.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Выключить и сохранить пароль'));
      await tester.pumpAndSettle();
      expect(first.canResume, isTrue);

      final reopened = _CountingChat(binding: () async => _binding);
      addTearDown(reopened.dispose);
      await reopened.ready;
      await tester.pumpWidget(_screen(reopened));
      expect(reopened.attempts, 0);
      expect(reopened.unlocked, isFalse);
      final toggle = tester.widget<Switch>(find.byType(Switch)).onChanged!;
      // Use a real event loop for DarkMessage's isolate. Simulate duplicate
      // callbacks before Flutter can repaint the disabled switch.
      await tester.runAsync(() async {
        toggle(true);
        toggle(true);
        await reopened.pending;
      });
      await tester.pumpAndSettle();
      expect(reopened.attempts, 1);
      expect(reopened.fingerprint, code);
      expect(reopened.remembered, isTrue);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(
        find.text('При следующем включении придётся снова ввести пароль.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Выключить без сохранения'));
      await tester.pumpAndSettle();
      expect(reopened.canResume, isFalse);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
      expect(reopened.attempts, 1);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  testWidgets('Busy toggle and manual recovery for a damaged saved record', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'maxim_dm_password_${_binding}_paused': '{}',
    });
    Completer<String>? held;
    final dark = _CountingChat(binding: () async => held?.future ?? _binding);
    addTearDown(dark.dispose);
    await dark.ready;
    await tester.pumpWidget(_screen(dark, compact: true));
    held = Completer<String>();
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(find.byType(TextField), findsNothing);
    held.complete(_binding);
    await tester.pumpAndSettle();
    expect(dark.enabled, isFalse);
    expect(find.text('Не удалось применить настройки.'), findsOneWidget);
    await tester.tap(find.text('Не удалось применить настройки.'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('Забыть пароль'));
    await tester.pumpAndSettle();
    expect(dark.canResume, isFalse);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
  });

  testWidgets('A new account never inherits an in-flight toggle or its error', (
    tester,
  ) async {
    const other = 'maxim_dm_v1_99_peer_77';
    FlutterSecureStorage.setMockInitialValues({
      'maxim_dm_password_${_binding}_paused': '{}',
      'maxim_dm_password_${other}_paused': '{}',
    });
    Completer<String>? held;
    final first = _CountingChat(binding: () async => held?.future ?? _binding);
    final second = _CountingChat(binding: () async => other);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await Future.wait([first.ready, second.ready]);
    await tester.pumpWidget(_screen(first));
    held = Completer<String>();
    final stale = tester.widget<Switch>(find.byType(Switch)).onChanged!;
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pumpWidget(_screen(second));
    held.complete(_binding);
    await tester.pumpAndSettle();
    stale(true);
    await tester.pumpAndSettle();
    expect(first.attempts, 1);
    expect(second.attempts, 0);
    expect(second.canResume, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Не удалось применить настройки.'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });
}
