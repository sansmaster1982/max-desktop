import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/widgets/attach_preview.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';

// Stop before platform channels, media downloads or playback. Counting reads
// distinguishes a genuine retry from leaving the previous error on screen.
class _OfflineClient extends Fake implements MaxClient {
  int sessionChecks = 0;

  @override
  int? get myProfileId {
    sessionChecks++;
    return null;
  }
}

class _ChatNavigation extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

void main() {
  const phones = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  const voice = MaxAttach(type: MaxAttachType.audio, durationMs: 8000);
  late _OfflineClient client;
  late _ChatNavigation navigation;

  Future<void> openChat(WidgetTester tester, MaxAttach attachment) async {
    client = _OfflineClient();
    navigation = _ChatNavigation();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [maxClientProvider.overrideWithValue(client)],
        child: MaterialApp(
          navigatorObservers: [navigation],
          home: Scaffold(
            appBar: AppBar(title: const Text('Тестовый чат')),
            body: Center(
              child: SizedBox(
                width: 220,
                child: AttachPreview(
                  attach: attachment,
                  chatId: 7,
                  messageServerId: null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectInChat(WidgetTester tester) {
    expect(navigation.pushes, 0);
    expect(find.text('Тестовый чат'), findsOneWidget);
    expect(find.byType(AttachPreview), findsOneWidget);
    expect(find.byType(MediaPlayerScreen), findsNothing);
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'Voice playback and retry stay inside the chat even without a session',
    (tester) async {
      await openChat(tester, voice);
      final retry = find.bySemanticsLabel(RegExp('Повторить'));
      expect(retry, findsNothing);
      final beforePlay = client.sessionChecks;
      await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести аудио')));
      await tester.pumpAndSettle();
      expectInChat(tester);
      expect(client.sessionChecks, greaterThan(beforePlay));
      expect(
        find.descendant(
          of: find.byType(AttachPreview),
          matching: find.textContaining('Сеанс завершён'),
        ),
        findsOneWidget,
      );
      final beforeRetry = client.sessionChecks;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expectInChat(tester);
      expect(client.sessionChecks, greaterThan(beforeRetry));
      expect(retry, findsOneWidget);
    },
    variant: phones,
  );

  testWidgets(
    'A sealed document with a misleading audio type never starts playback',
    (tester) async {
      await openChat(tester, voice.copyWith(fileName: 'private.DARKM'));
      final beforePlay = client.sessionChecks;
      await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести аудио')));
      await tester.pumpAndSettle();
      expectInChat(tester);
      expect(client.sessionChecks, beforePlay);
      expect(find.bySemanticsLabel(RegExp('Повторить')), findsNothing);
      expect(
        find.text('Откройте зашифрованное вложение через Dark Message.'),
        findsOneWidget,
      );
    },
    variant: phones,
  );

  for (final type in [MaxAttachType.video, MaxAttachType.videoMsg]) {
    testWidgets(
      '${type.name} still opens the dedicated player and returns to the chat',
      (tester) async {
        await openChat(tester, MaxAttach(type: type, durationMs: 11000));
        await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести видео')));
        await tester.pumpAndSettle();
        expect(navigation.pushes, 1);
        expect(find.byType(MediaPlayerScreen), findsOneWidget);
        expect(find.text('Тестовый чат'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AttachPreview), findsOneWidget);
        expect(find.text('Тестовый чат'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: phones,
    );
  }
}
