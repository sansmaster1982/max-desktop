import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';

class _Client extends Fake implements MaxClient {
  @override
  int? myProfileId = 7;
}

class _Session extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedIn);

  void signOut() => state = const SessionState(status: SessionStatus.signedOut);
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [];
}

class _History extends ChatHistoryController {
  int syncs = 0;

  @override
  Future<List<MaxMessage>> build(int chatId) async => [];

  @override
  Future<void> syncFromServer({int count = 50}) async {
    syncs++;
  }
}

void main() {
  testWidgets('Only the open chat catches up once per same-account reconnect', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final client = _Client();
    final session = _Session();
    final states = StreamController<MaxConnectionState>.broadcast();
    addTearDown(states.close);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(client),
          sessionProvider.overrideWith(() => session),
          connectionStateProvider.overrideWith((ref) => states.stream),
          chatsListProvider.overrideWith(_Chats.new),
          chatHistoryProvider.overrideWith(_History.new),
          for (final id in [42, 43])
            darkChatProvider(id).overrideWith(
              (_) => DarkChat(binding: () async => 'maxim_dm_v1_7_chat_$id'),
            ),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          home: const ChatScreen(chatId: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scope = ProviderScope.containerOf(navigator.currentContext!);
    int syncs(int id) =>
        (scope.read(chatHistoryProvider(id).notifier) as _History).syncs;

    Future<void> reconnect() async {
      states
        ..add(MaxConnectionState.reconnecting)
        ..add(MaxConnectionState.reconnecting)
        ..add(MaxConnectionState.connected)
        ..add(MaxConnectionState.connected);
      await tester.pump();
    }

    states
      ..add(MaxConnectionState.connecting)
      ..add(MaxConnectionState.connected);
    await tester.pump();
    expect(syncs(42), 0);

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const ChatScreen(chatId: 43)),
    );
    await tester.pumpAndSettle();
    await reconnect();
    expect(syncs(42), 0);
    expect(syncs(43), 1);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await reconnect();
    expect(syncs(42), 1);
    expect(syncs(43), 1);

    client.myProfileId = 8;
    await reconnect();
    expect(syncs(42), 1);
    client.myProfileId = 7;
    session.signOut();
    await reconnect();
    expect(syncs(42), 1);
  });
}
