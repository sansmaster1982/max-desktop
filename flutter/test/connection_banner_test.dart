import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/mobile_link.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/widgets/connection_banner.dart';

class _Client extends Fake implements MaxClient {
  @override
  int retryInSeconds = 12;
  @override
  String? lastDisconnectReason = 'Нет ответа от сервера';

  int retries = 0;

  @override
  void retryConnection() {
    retries++;
    retryInSeconds = 0;
  }
}

void main() {
  Future<void> mount(
    WidgetTester tester,
    Stream<MaxConnectionState> states, [
    _Client? client,
  ]) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          connectionStateProvider.overrideWith((ref) => states),
          maxClientProvider.overrideWith((ref) {
            if (client == null) throw StateError('Unexpected client lookup');
            return client;
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: ConnectionBanner())),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets(
    'countdown follows the transport even without a new stream event',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final states = StreamController<MaxConnectionState>();
      addTearDown(states.close);
      final client = _Client();
      states.add(MaxConnectionState.reconnecting);
      await mount(tester, states.stream, client);
      expect(
        find.text('Нет ответа от сервера. Повтор через 12 с'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Повторить'), findsNothing);

      client.retryInSeconds = 3;
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('через 3 с'), findsOneWidget);

      client.retryInSeconds = 0;
      await tester.pump(const Duration(seconds: 1));
      expect(client.retries, 0);
      expect(find.text('Повторить'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      states.add(MaxConnectionState.connected);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('Переподключение'), findsNothing);
      expect(client.retries, 0);
    },
  );

  testWidgets('automatic reconnect never offers a redundant retry button', (
    tester,
  ) async {
    final client = _Client();
    await mount(tester, Stream.value(MaxConnectionState.reconnecting), client);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('через 12 с'), findsOneWidget);

    client.retryInSeconds = 0;
    await tester.pump(const Duration(seconds: 1));
    expect(client.retries, 0);
    expect(find.text('Повторить'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    client.retryInSeconds = -1;
    client.lastDisconnectReason = null;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Нет соединения'), findsOneWidget);
    expect(find.text('Повторить'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('manual history refresh is only available on a usable link', () async {
    final states = StreamController<MaxConnectionState>();
    final links = StreamController<MobileLink>();
    addTearDown(states.close);
    addTearDown(links.close);
    final container = ProviderContainer(
      overrides: [
        connectionStateProvider.overrideWith((ref) => states.stream),
        mobileLinkProvider.overrideWith((ref) => links.stream),
      ],
    );
    addTearDown(container.dispose);
    bool canRefresh() => container.read(canRefreshChatsProvider);
    expect(canRefresh(), isFalse);
    states.add(MaxConnectionState.connected);
    await container.pump();
    expect(canRefresh(), isTrue);
    for (final link in [MobileLink.lost, MobileLink.blocked]) {
      links.add(link);
      await container.pump();
      expect(canRefresh(), isFalse);
    }
    states.add(MaxConnectionState.reconnecting);
    links.add(MobileLink.available);
    await container.pump();
    expect(canRefresh(), isFalse);
    states.add(MaxConnectionState.connected);
    await container.pump();
    expect(canRefresh(), isTrue);
  });

  testWidgets('a refused login can only be resumed manually', (tester) async {
    final client = _Client();
    await mount(tester, Stream.value(MaxConnectionState.loginPaused), client);
    await tester.pump(const Duration(minutes: 2));
    expect(find.textContaining('Автоповтор остановлен'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(client.retries, 0);
    await tester.tap(find.text('Повторить'));
    expect(client.retries, 1);
  });

  testWidgets('a connection stream override suffices outside reconnecting', (
    tester,
  ) async {
    final states = StreamController<MaxConnectionState>();
    addTearDown(states.close);
    states.add(MaxConnectionState.disconnected);
    await mount(tester, states.stream);
    expect(find.text('Нет соединения'), findsOneWidget);
    states.add(MaxConnectionState.connected);
    await tester.pump();
    await tester.pump();
    expect(find.text('Нет соединения'), findsNothing);
    expect(find.text('Повторить'), findsNothing);
  });
}
