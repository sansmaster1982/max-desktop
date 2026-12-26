import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/forward_picker_screen.dart';

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 39, title: 'Аркадий'),
    MaxChat(id: 40, title: 'Скрытый', isHidden: true),
    MaxChat(id: 41, serverChatId: 0, peerUserId: 7),
  ];
}

class _Forward extends Fake implements MessagesRepository {
  final sent = <(int, int, int)>[];
  Future<void> Function(int)? onSend;

  @override
  Future<void> forwardMessage({
    required int sourceChatId,
    required int messageId,
    required int targetChatId,
    required bool Function() current,
  }) async {
    expect(current(), isTrue);
    sent.add((sourceChatId, messageId, targetChatId));
    await onSend?.call(messageId);
  }
}

Future<_Forward> _openPicker(
  WidgetTester tester, {
  List<int>? ids,
  int? protectedChat,
}) async {
  FlutterSecureStorage.setMockInitialValues({
    if (protectedChat != null)
      'maxim_dm_v1_7_chat_$protectedChat': 'AQE${'A' * 80}',
  });
  final source = DarkChat(binding: () async => 'maxim_dm_v1_7_chat_42');
  final target = DarkChat(binding: () async => 'maxim_dm_v1_7_chat_41');
  await Future.wait([source.ready, target.ready]);
  final repo = _Forward();
  final picker =
      ids == null
          ? ForwardPickerScreen(
            messageId: 501,
            sourceChatId: 42,
            sourceRevision: source.revision,
          )
          : ForwardPickerScreen.multiple(
            messageIds: ids,
            sourceChatId: 42,
            sourceRevision: source.revision,
          );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        chatsListProvider.overrideWith(_Chats.new),
        darkChatProvider(42).overrideWith((_) => source),
        darkChatProvider(41).overrideWith((_) => target),
        messagesRepositoryProvider.overrideWith((_) async => repo),
      ],
      child: MaterialApp(
        home: Builder(
          builder:
              (context) => Scaffold(
                body: TextButton(
                  onPressed:
                      () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(builder: (_) => picker),
                      ),
                  child: const Text('Выбрать'),
                ),
              ),
        ),
      ),
    ),
  );
  await _tap(tester, 'Выбрать');
  return repo;
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  if (text == 'Избранное') {
    // A progress indicator keeps animating behind the confirmation.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  } else {
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'Forward picker sends only once to the confirmed destination',
    (tester) async {
      tester.view.physicalSize = const Size(320, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final repo = await _openPicker(tester);
      expect(find.text('Скрытый'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Избранное')).dy,
        lessThan(tester.getTopLeft(find.text('Аркадий')).dy),
      );
      await tester.enterText(find.byType(TextField), 'Избр');
      await tester.pumpAndSettle();
      expect(find.text('Аркадий'), findsNothing);
      await _tap(tester, 'Избранное');
      expect(find.text('Переслать сообщение?'), findsOneWidget);
      await _tap(tester, 'Отмена');
      expect(repo.sent, isEmpty);
      await _tap(tester, 'Избранное');
      await _tap(tester, 'Переслать');
      expect(repo.sent, [(42, 501, 41)]);
      expect(find.byType(ForwardPickerScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'One confirmation forwards distinct IDs in order, one at a time',
    (tester) async {
      final ids = [503, 501, 503, 502];
      final repo = await _openPicker(tester, ids: ids);
      ids.clear();
      final first = Completer<void>();
      repo.onSend = (id) async {
        if (id == 503) await first.future;
      };
      await _tap(tester, 'Избранное');
      expect(find.text('Переслать выбранные сообщения (3)?'), findsOneWidget);
      expect(repo.sent, isEmpty);
      await _tap(tester, 'Отмена');
      expect(repo.sent, isEmpty);
      await _tap(tester, 'Избранное');
      await tester.tap(find.text('Переслать'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(find.text('Аркадий'));
      await tester.pump();
      expect(repo.sent, [(42, 503, 41)]);
      expect(find.byType(AlertDialog), findsNothing);
      first.complete();
      await tester.pumpAndSettle();
      expect(repo.sent, [(42, 503, 41), (42, 501, 41), (42, 502, 41)]);
      expect(find.byType(ForwardPickerScreen), findsNothing);
      expect(find.text('Переслано в «Избранное»'), findsOneWidget);
    },
  );

  for (final failed in [1, 2]) {
    testWidgets('Unconfirmed write $failed stops the batch without replay', (
      tester,
    ) async {
      final repo = await _openPicker(tester, ids: [1, 2, 3]);
      repo.onSend = (id) async {
        if (id == failed) throw TimeoutException('Unconfirmed');
      };
      await _tap(tester, 'Избранное');
      await _tap(tester, 'Переслать');
      expect(repo.sent, [(42, 1, 41), if (failed == 2) (42, 2, 41)]);
      expect(find.byType(ForwardPickerScreen), findsNothing);
      expect(
        find.textContaining('Подтверждено ${failed - 1} из 3'),
        findsOneWidget,
      );
      expect(find.textContaining('Переслано в'), findsNothing);
    });
  }

  for (final chat in [41, 42]) {
    testWidgets('A protected chat ($chat) blocks the whole selection', (
      tester,
    ) async {
      final repo = await _openPicker(tester, ids: [1, 2], protectedChat: chat);
      await _tap(tester, 'Избранное');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('защищённых чатов'), findsOneWidget);
      expect(repo.sent, isEmpty);
    });
  }

  testWidgets('A missing server ID blocks the selection before any write', (
    tester,
  ) async {
    final repo = await _openPicker(tester, ids: [1, 0, 2]);
    await _tap(tester, 'Избранное');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Пересылка этого сообщения недоступна.'), findsOneWidget);
    expect(repo.sent, isEmpty);
  });

  testWidgets('An intervening dialog survives an interrupted batch', (
    tester,
  ) async {
    final repo = await _openPicker(tester, ids: [1, 2]);
    final context = tester.element(find.byType(ForwardPickerScreen));
    repo.onSend = (_) async {
      unawaited(
        showDialog<void>(
          context: context,
          builder:
              (ctx) => AlertDialog(
                title: const Text('Звонок'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Закрыть'),
                  ),
                ],
              ),
        ),
      );
    };
    await _tap(tester, 'Избранное');
    await _tap(tester, 'Переслать');
    expect(repo.sent, [(42, 1, 41)]);
    expect(find.text('Звонок'), findsOneWidget);
    await _tap(tester, 'Закрыть');
    expect(find.byType(ForwardPickerScreen), findsNothing);
    expect(find.text('Выбрать'), findsOneWidget);
  });

  testWidgets('The picker checks the policy again between messages', (
    tester,
  ) async {
    final repo = await _openPicker(tester, ids: [1, 2]);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ForwardPickerScreen)),
      listen: false,
    );
    repo.onSend = (_) async => container.invalidate(darkChatProvider(41));
    await _tap(tester, 'Избранное');
    await _tap(tester, 'Переслать');
    expect(repo.sent, [(42, 1, 41)]);
    expect(find.textContaining('Подтверждено 1 из 2'), findsOneWidget);
    expect(find.byType(ForwardPickerScreen), findsNothing);
  });
}
