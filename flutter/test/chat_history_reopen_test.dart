import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/chats_repository.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';

class _Client extends Fake implements MaxClient {
  @override
  int myProfileId = 7;
}

class _SignedIn extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedIn);
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [const MaxChat(id: 42, peerUserId: 8)];
  void bind({int? timeMs, String? preview}) =>
      state = AsyncData([
        MaxChat(
          id: 42,
          peerUserId: 8,
          serverChatId: 710,
          lastMessageTimeMs: timeMs,
          lastMessagePreview: preview,
        ),
      ]);
}

class _LocalChats extends Fake implements ChatsRepository {
  @override
  Future<void> ensureExists(
    int chatId, {
    String? title,
    int? peerUserId,
  }) async {}
}

class _Messages extends Fake implements MessagesRepository {
  final changes = StreamController<int>.broadcast();
  bool failed = false, more = true, bound = true;
  int syncs = 0;
  int checks = 0;
  Completer<void>? delayCheck;
  int older = 0;
  final items = <MaxMessage>[];
  MaxMessage? nextRemote;
  MaxMessage? pushedReply;

  @override
  Future<({int? id, int time, bool ahead})?> latestRemoteMessage(
    int chatId,
  ) async {
    checks++;
    final last = pushedReply ?? nextRemote ?? items.lastOrNull;
    await delayCheck?.future;
    return last == null
        ? null
        : (
          id: last.id,
          time: last.timeMs,
          ahead: pushedReply != null && nextRemote != null,
        );
  }

  @override
  Stream<int> get changedChats => changes.stream;
  @override
  bool historyFailed(int chatId) => failed;
  @override
  bool hasEarlier(int chatId) => bound && items.isNotEmpty && more;
  @override
  Future<List<MaxMessage>> localHistory(int chatId, {int limit = 200}) async =>
      items.toList();
  @override
  Future<void> clearLocalHistory(int chatId) async => items.clear();
  @override
  Future<List<MaxMessage>> syncHistory(int chatId, {int count = 50}) async {
    syncs++;
    if (bound && !failed) {
      if (items.isEmpty) {
        items.add(
          const MaxMessage(
            chatId: 42,
            id: 2,
            timeMs: 2000,
            senderId: 8,
            direction: MessageDirection.incoming,
            text: 'Из MAX до входа',
          ),
        );
      }
      if (nextRemote case final message?) {
        items.add(message);
        items.sort((a, b) => a.timeMs.compareTo(b.timeMs));
        nextRemote = null;
      }
      changes.add(chatId);
    }
    return items;
  }

  @override
  Future<List<MaxMessage>> loadOlder(int chatId, {int count = 50}) async {
    older++;
    if (failed) return items;
    more = false;
    items.insert(
      0,
      const MaxMessage(
        chatId: 42,
        id: 1,
        timeMs: 1000,
        senderId: 8,
        direction: MessageDirection.incoming,
        text: 'Ещё раньше',
      ),
    );
    changes.add(chatId);
    return items;
  }
}

class _PagedMessages extends _Messages {
  _PagedMessages(this.latest);

  final int latest;
  final requests = <int>[];
  late int cursor;

  static MaxMessage row(int id) => MaxMessage(
    id: id,
    chatId: 42,
    timeMs: id * 1000,
    senderId: 8,
    direction: MessageDirection.incoming,
    text: 'MAX $id',
  );

  @override
  Future<List<MaxMessage>> localHistory(int chatId, {int limit = 200}) async =>
      items.reversed.take(limit).toList().reversed.toList();

  List<MaxMessage> _page(int end, int count) {
    requests.add(count);
    final first = end > count ? end - count + 1 : 1;
    final page = [for (var id = end; id >= first; id--) row(id)];
    cursor = first;
    more = first > 1;
    final known = items.map((m) => m.id).toSet();
    items.addAll(page.where((m) => !known.contains(m.id)));
    items.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    changes.add(42);
    return page;
  }

  @override
  Future<List<MaxMessage>> syncHistory(int chatId, {int count = 50}) async =>
      _page(latest, count);

  @override
  Future<List<MaxMessage>> loadOlder(int chatId, {int count = 50}) async {
    older++;
    return _page(cursor, count);
  }
}

void main() {
  late _Messages messages;
  late _Chats chats;
  late GlobalKey<NavigatorState> nav;

  Future<void> showChat(WidgetTester tester) async {
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => const ChatScreen(chatId: 42, title: 'Диалог'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> setup(WidgetTester tester, {_Messages? repository}) async {
    FlutterSecureStorage.setMockInitialValues({});
    messages = repository ?? _Messages();
    chats = _Chats();
    addTearDown(messages.changes.close);
    nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(_Client()),
          sessionProvider.overrideWith(_SignedIn.new),
          canRefreshChatsProvider.overrideWithValue(true),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(MaxConnectionState.connected),
          ),
          chatsRepositoryProvider.overrideWith((ref) async => _LocalChats()),
          chatsListProvider.overrideWith(() => chats),
          messagesRepositoryProvider.overrideWith((ref) async => messages),
          darkChatProvider(42).overrideWith(
            (_) => DarkChat(binding: () async => 'maxim_dm_v1_7_chat_42'),
          ),
        ],
        child: MaterialApp(navigatorKey: nav, home: const Scaffold()),
      ),
    );
  }

  Future<ProviderContainer> openHistory(
    WidgetTester tester,
    _PagedMessages repo,
  ) async {
    await setup(tester, repository: repo);
    final scope = ProviderScope.containerOf(nav.currentContext!);
    await scope.read(chatHistoryProvider(42).future);
    await tester.pumpAndSettle();
    return scope;
  }

  testWidgets('first visit without cache only fetches one page', (
    tester,
  ) async {
    final repo = _PagedMessages(300);
    final scope = await openHistory(tester, repo);
    expect(repo.requests, [50]);
    expect(scope.read(chatHistoryProvider(42)).requireValue, hasLength(50));
  });

  testWidgets('a single new push does not mask a gap to the old cache', (
    tester,
  ) async {
    final repo = _PagedMessages(110);
    repo.items.addAll([
      for (var id = 1; id <= 30; id++) _PagedMessages.row(id),
      _PagedMessages.row(110),
    ]);
    final scope = await openHistory(tester, repo);
    expect(repo.requests, [50, 50]);
    expect(scope.read(chatHistoryProvider(42)).requireValue.map((m) => m.id), [
      for (var id = 1; id <= 110; id++) id,
    ]);
    await scope.read(chatHistoryProvider(42).notifier).syncFromServer();
    expect(repo.older, 1, reason: 'no further gap in the latest page');
  });

  testWidgets('a big gap is bounded and scroll advances past cached pages', (
    tester,
  ) async {
    final repo = _PagedMessages(500);
    repo.items.addAll([
      for (var id = 1; id <= 250; id++) _PagedMessages.row(id),
    ]);
    final scope = await openHistory(tester, repo);
    expect(repo.requests, [50, 50, 50]);
    expect(repo.cursor, 353);
    final history = chatHistoryProvider(42);
    expect(scope.read(history).requireValue, hasLength(200));
    await scope.read(history.notifier).loadOlder();
    await tester.pumpAndSettle();
    expect(repo.cursor, 304);
    expect(scope.read(history).requireValue, hasLength(250));
    expect(scope.read(history).requireValue.map((m) => m.id), contains(304));
  });

  testWidgets(
    'old cached controller refreshes on reopen after an offline visit',
    (tester) async {
      await setup(tester);
      messages.failed = true;
      await showChat(tester);
      expect(find.text('Не удалось загрузить историю'), findsOneWidget);
      expect(find.text('Сообщений пока нет'), findsNothing);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      messages.failed = false;
      await showChat(tester);
      expect(messages.syncs, 2);
      expect(find.text('Из MAX до входа'), findsOneWidget);
    },
  );

  testWidgets('a late server route refreshes the open contact without a send', (
    tester,
  ) async {
    await setup(tester);
    messages.bound = false;
    await showChat(tester);
    expect(messages.syncs, 1);
    messages.bound = true;
    chats.bind();
    await tester.pumpAndSettle();
    expect(messages.syncs, 2);
    expect(find.text('Из MAX до входа'), findsOneWidget);
  });

  testWidgets(
    'a newer preview on the same route fetches missing text after 350 ms',
    (tester) async {
      await setup(tester);
      await showChat(tester);
      chats.bind(timeMs: 2000, preview: 'Из MAX до входа');
      await tester.pumpAndSettle();
      expect(messages.syncs, 2);
      messages.nextRemote = const MaxMessage(
        chatId: 42,
        id: 3,
        timeMs: 3000,
        senderId: 7,
        direction: MessageDirection.outgoing,
        text: 'Отправлено из обычного MAX',
      );
      chats.bind(timeMs: 3000, preview: 'Отправлено…');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 349));
      expect(messages.syncs, 2);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(messages.syncs, 3);
      expect(find.text('Отправлено из обычного MAX'), findsOneWidget);
    },
  );

  testWidgets(
    'a full push during the preview delay avoids a redundant history request',
    (tester) async {
      await setup(tester);
      await showChat(tester);
      chats.bind(timeMs: 2000, preview: 'Из MAX до входа');
      await tester.pumpAndSettle();
      expect(messages.syncs, 2);
      chats.bind(timeMs: 3000, preview: 'MAX 3');
      await tester.pump(const Duration(milliseconds: 100));
      messages.items.add(_PagedMessages.row(3));
      messages.changes.add(42);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('MAX 3'), findsOneWidget);
      expect(messages.syncs, 2);
    },
  );

  testWidgets(
    'silent send in the other MAX client is shown without reopening',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await setup(tester);
      await showChat(tester);
      final before = messages.syncs;
      messages.nextRemote = const MaxMessage(
        id: 8,
        timeMs: 2000, // A different server ID can share the previous timestamp.
        chatId: 42,
        senderId: 7,
        direction: MessageDirection.outgoing,
        text: 'Отправлено из другого клиента',
      );
      // No MESSAGE, preview, reconnect or lifecycle event.
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.text('Отправлено из другого клиента'), findsOneWidget);
      expect(messages.syncs, before + 1);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(messages.checks, 2);
      expect(messages.syncs, before + 1);
    },
  );

  testWidgets('a quick push reply does not mask an earlier silent send', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await setup(tester);
    await showChat(tester);
    messages.nextRemote = const MaxMessage(
      id: 3,
      chatId: 42,
      timeMs: 3000,
      senderId: 7,
      direction: MessageDirection.outgoing,
      text: 'Из MAX до ответа',
    );
    messages.pushedReply = _PagedMessages.row(4);
    messages.items.add(messages.pushedReply!);
    messages.changes.add(42);
    await tester.pumpAndSettle();
    expect(find.text('Из MAX до ответа'), findsNothing);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.text('Из MAX до ответа'), findsOneWidget);
    expect(messages.items.map((m) => m.id), [2, 3, 4]);
    await tester.pump(const Duration(seconds: 16));
    expect(messages.syncs, 2);
  });

  testWidgets('a silent check cannot undo clearing local history', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await setup(tester);
    await showChat(tester);
    final scope = ProviderScope.containerOf(nav.currentContext!);
    messages.nextRemote = _PagedMessages.row(4);
    messages.delayCheck = Completer<void>();
    await tester.pump(const Duration(seconds: 16));
    await scope.read(chatHistoryProvider(42).notifier).clearLocalHistory();
    messages.delayCheck!.complete();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(messages.items, isEmpty);
    expect(messages.syncs, 1);
  });

  testWidgets(
    'visible Windows chat checks while typing in a different window',
    (tester) async {
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      await setup(tester);
      await showChat(tester);
      lifecycle(AppLifecycleState.inactive);
      messages.nextRemote = _PagedMessages.row(4);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.text('MAX 4'), findsOneWidget);
      lifecycle(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 31));
      expect(messages.checks, 1);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('a delayed head check cannot refresh a covered or closed chat', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await setup(tester);
    await showChat(tester);
    messages.nextRemote = _PagedMessages.row(4);
    messages.delayCheck = Completer<void>();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump(const Duration(seconds: 16));
    expect(messages.checks, 1);
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold()),
      ),
    );
    await tester.pumpAndSettle();
    messages.delayCheck!.complete();
    await tester.pump(const Duration(seconds: 16));
    expect(messages.checks, 1);
    expect(messages.syncs, 1);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(messages.syncs, 2);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    final last = messages.checks;
    await tester.pump(const Duration(minutes: 1));
    expect(messages.checks, last);
  });

  testWidgets(
    'a pending check does not import another account or race a push',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await setup(tester);
      await showChat(tester);
      final scope = ProviderScope.containerOf(nav.currentContext!);
      final client = scope.read(maxClientProvider) as _Client;
      messages.nextRemote = _PagedMessages.row(4);
      messages.delayCheck = Completer<void>();
      await tester.pump(const Duration(seconds: 16));
      expect(messages.checks, 1);
      messages.items.add(messages.nextRemote!);
      messages.changes.add(42);
      await tester.pumpAndSettle();
      messages.delayCheck!.complete();
      await tester.pumpAndSettle();
      expect(messages.syncs, 1);
      messages.nextRemote = _PagedMessages.row(5);
      messages.delayCheck = Completer<void>();
      await tester.pump(const Duration(seconds: 16));
      expect(messages.checks, 2);
      client.myProfileId = 9;
      messages.delayCheck!.complete();
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(messages.checks, 2);
      expect(messages.syncs, 1);
    },
  );

  testWidgets(
    'only a real pause refreshes the active chat on a connected socket',
    (tester) async {
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      await setup(tester);
      await showChat(tester);
      expect(messages.syncs, 1);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(messages.syncs, 1);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 45));
      expect(messages.checks, 0);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(messages.syncs, 2);
    },
  );

  testWidgets(
    'short history can page without scrolling and retry the same page',
    (tester) async {
      await setup(tester);
      await showChat(tester);
      messages.failed = true;
      await tester.tap(find.text('Загрузить предыдущие сообщения'));
      await tester.pumpAndSettle();
      expect(find.text('Из MAX до входа'), findsOneWidget);
      messages.failed = false;
      await tester.tap(find.text('Загрузить историю ещё раз'));
      await tester.pumpAndSettle();
      expect(messages.older, 2);
      expect(messages.syncs, 1);
      expect(find.text('Ещё раньше'), findsOneWidget);
      expect(find.text('Загрузить предыдущие сообщения'), findsNothing);
    },
  );
}
