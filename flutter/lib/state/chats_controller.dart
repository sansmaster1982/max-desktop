import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../data/local/dark_outbox_policy.dart';
import '../data/max/models/attach.dart';
import '../data/max/models/chat.dart';
import '../data/max/models/message.dart';
import '../data/max/models/upload_input.dart';
import 'dark_chat.dart';
import 'device_protection.dart';
import 'providers.dart';
import 'session_controller.dart';

/// Поток списка чатов, перерисовывается при любом изменении.
class ChatsListController extends AsyncNotifier<List<MaxChat>> {
  StreamSubscription? _sub;

  @override
  Future<List<MaxChat>> build() async {
    final repo = await ref.watch(chatsRepositoryProvider.future);
    final msgRepo = await ref.watch(messagesRepositoryProvider.future);
    _sub?.cancel();
    _sub = msgRepo.changedChats.listen((_) => _reload());
    ref.onDispose(() => _sub?.cancel());
    return repo.listLocal();
  }

  Future<void> _reload() async {
    final repo = await ref.read(chatsRepositoryProvider.future);
    state = AsyncData(await repo.listLocal());
  }

  Future<void> refresh() => _reload();

  Future<bool> refreshFromServer() async {
    try {
      final repo = await ref.read(messagesRepositoryProvider.future);
      await repo.refreshChats();
      await _reload();
      return true;
    } catch (_) {
      // Keep the visible cached list while the connection recovers.
      return false;
    }
  }

  Future<void> markRead(int chatId) async {
    final repo = await ref.read(chatsRepositoryProvider.future);
    await repo.markRead(chatId);
    await _reload();
  }

  Future<bool> markUnread(int chatId, int messageId) async {
    final db = await ref.read(appDatabaseProvider.future);
    if (!await db.markUnread(chatId, messageId)) return false;
    await _reload();
    return true;
  }

  Future<void> togglePin(int chatId, bool pinned) async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.setChatFlag(chatId, pinned: pinned);
    await _reload();
  }

  Future<void> toggleArchive(int chatId, bool archived) async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.setChatFlag(chatId, archived: archived);
    await _reload();
  }

  Future<void> toggleMute(int chatId, bool muted) async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.setChatFlag(chatId, muted: muted);
    await _reload();
  }
}

final chatsListProvider =
    AsyncNotifierProvider<ChatsListController, List<MaxChat>>(
      ChatsListController.new,
    );

/// Подсказка «этот chatId — диалог 1:1 с этим peerUserId», выставляется
/// навигацией (ContactsScreen._openChat) ДО построения ChatHistoryController.
/// Нужна, чтобы отправка в новый диалог шла по userId, а не по chatId.
final dialogPeerHintProvider = StateProvider.family<int?, int>(
  (ref, chatId) => null,
);

/// A direct dialog can be opened by the server chat ID or by a contact.
/// Keep both entry points bound to the same per-account protection policy.
final darkChatProvider = ChangeNotifierProvider.family<DarkChat, int>((
  ref,
  chatId,
) {
  final session = ref.watch(sessionProvider);
  final auth = ref.watch(secureStorageProvider);
  final client = ref.watch(maxClientProvider);
  final messages = ref.watch(messagesRepositoryProvider.future);
  final expectedOwner = client.myProfileId;
  final hint = ref.watch(dialogPeerHintProvider(chatId));
  final onWindows = defaultTargetPlatform == TargetPlatform.windows;
  final chat = DarkChat(
    desktopStorage: onWindows ? auth : null,
    authorizePreview:
        (binding) =>
            ref.read(deviceProtectionProvider).authorizePreview(binding),
    authorizeResume: (binding) async {
      final protection = ref.read(deviceProtectionProvider);
      final allowed = await protection.authorizeResume(binding);
      final error = protection.error;
      if (!allowed && error != null) throw DarkChatError(error);
      return allowed;
    },
    resolveProtectionBinding: (key) async {
      // Old dialogs can still have a chat-scoped verifier. Their preference
      // must survive the switch to the peer key when encryption is paused.
      if (!key.contains('_chat_')) return key;
      final row = await (await messages).db.chat(chatId);
      if (row?.isGroup == true || row?.isChannel == true) return key;
      final peer = row?.peerUserId ?? hint;
      if (peer == null || peer <= 0 || (hint != null && hint != peer)) {
        throw StateError('Адресат не подтверждён');
      }
      return DarkOutboxPolicy.binding(expectedOwner!, chatId, false, peer);
    },
    holdUnprotected: (binding) async {
      await (await messages).holdUnprotected(chatId, binding);
    },
    binding: () async {
      if (session.status != SessionStatus.signedIn) {
        throw StateError('Нет сессии');
      }
      final owner = await auth.readMyUserId();
      if (owner == null ||
          owner <= 0 ||
          owner != expectedOwner ||
          owner != client.myProfileId) {
        throw StateError('Нет аккаунта');
      }
      final key = await (await messages).darkBindingFor(
        owner,
        chatId,
        hint: hint,
      );
      if (key == null) throw StateError('Неизвестный чат');
      return key;
    },
  );
  Timer? timer;
  DateTime? paused;
  const delay = Duration(minutes: 1);
  void startLockTimer() {
    chat.pauseReading();
    paused = DateTime.now();
    timer?.cancel();
    timer = Timer(delay, chat.lockForBackground);
  }

  void showChat() {
    if (paused != null && DateTime.now().difference(paused!) >= delay) {
      chat.lockForBackground();
    }
    // A restored window may be visible but inactive in split screen.
    // Leave the lock timer and password restoration to onResume.
    chat.resumeReading();
  }

  final listener = AppLifecycleListener(
    onExitRequested:
        onWindows
            ? () async {
              await chat.desktopDraft?.settled;
              return AppExitResponse.exit;
            }
            : null,
    // Windows reaches hidden when minimized and never transitions to paused.
    onHide: onWindows ? startLockTimer : null,
    onPause: onWindows ? null : startLockTimer,
    onShow: showChat,
    onResume: () {
      timer?.cancel();
      showChat();
      // The timer may have fired even if the device clock moved backwards.
      if (chat.needsRestore) ref.invalidateSelf();
      paused = null;
    },
  );
  ref.onDispose(() {
    timer?.cancel();
    listener.dispose();
  });
  return chat;
});

/// Сообщения конкретного чата. Если есть локальные - отдаём сразу,
/// параллельно подтягиваем свежие с сервера.
class ChatHistoryController extends FamilyAsyncNotifier<List<MaxMessage>, int> {
  StreamSubscription? _sub;
  late int _chatId;
  bool _loadingOlder = false;
  bool _syncing = false;
  bool _retryOlder = false;
  bool _refreshAfter = false;
  bool _checkingHead = false;
  bool _cleared = false;
  bool _failed = false;
  bool _more = false;
  int _generation = 0;
  int _read = 0;
  int _historyLimit = 200;

  bool get syncing => _syncing;
  bool get historyFailed => _failed;
  Future<void> retryHistory() => _retryOlder ? loadOlder() : syncFromServer();
  bool get hasEarlier =>
      _more || (state.valueOrNull?.length ?? 0) >= _historyLimit;

  /// Истинно пока идёт догрузка более старых сообщений — UI рисует спиннер.
  bool get isLoadingOlder => _loadingOlder;

  @override
  Future<List<MaxMessage>> build(int chatId) async {
    _chatId = chatId;
    final generation = ++_generation;
    _syncing = _loadingOlder = _failed = _more = false;
    _retryOlder = _refreshAfter = false;
    _checkingHead = _cleared = false;
    ref.onDispose(() {
      _generation++;
      _sub?.cancel();
    });
    final repo = await ref.watch(messagesRepositoryProvider.future);
    if (generation != _generation) return const [];
    final chatsRepo = await ref.watch(chatsRepositoryProvider.future);
    if (generation != _generation) return const [];
    _sub?.cancel();
    _sub = repo.changedChats.where((c) => c == chatId).listen((_) => _reload());
    final peerHint = ref.read(dialogPeerHintProvider(chatId));
    await chatsRepo.ensureExists(chatId, peerUserId: peerHint);
    final local = await repo.localHistory(chatId, limit: _historyLimit);
    if (generation == _generation) {
      unawaited(_sync(50, openingCache: local));
    }
    return local;
  }

  Future<void> _reload() async {
    final generation = _generation;
    final read = ++_read;
    final repo = await ref.read(messagesRepositoryProvider.future);
    if (generation != _generation) return;
    final rows = await repo.localHistory(_chatId, limit: _historyLimit);
    if (generation == _generation && read == _read) state = AsyncData(rows);
  }

  Future<void> send(
    String text, {
    required Object revision,
    int? replyToId,
    String? replyToPreview,
    bool forwarding = false,
  }) async {
    final dark = ref.read(darkChatProvider(_chatId));
    final repo = await ref.read(messagesRepositoryProvider.future);
    await dark.queueText(
      revision: revision,
      text: text,
      ordinaryOnly: forwarding || replyToId != null || replyToPreview != null,
      deliver: (body) async {
        await repo.sendText(
          _chatId,
          body,
          darkBinding: dark.deliveryBinding,
          replyToId: replyToId,
          replyToPreview: replyToPreview,
        );
      },
    );
  }

  Future<void> syncFromServer({int count = 50}) => _sync(count);

  /// No spinner, history rewrite or pagination reset for an unchanged chat.
  /// Keep normal pushes/reconnects free to update it while awaiting metadata.
  Future<void> checkForMissedMessages(bool Function() visible) async {
    final generation = _generation;
    bool ready() =>
        generation == _generation &&
        !_cleared &&
        !_syncing &&
        !_loadingOlder &&
        !(_failed && _retryOlder) &&
        state.hasValue &&
        visible();
    if (_checkingHead || !ready()) return;
    _checkingHead = true;
    try {
      final repo = await ref.read(messagesRepositoryProvider.future);
      if (!ready()) return;
      final head = await repo.latestRemoteMessage(_chatId);
      if (head == null || !ready()) return;
      final missing =
          head.id != null &&
          head.id != 0 &&
          !state.requireValue.any((m) => m.id == head.id);
      if (head.ahead || missing) await syncFromServer();
    } catch (_) {
      // A timeout during a background check must not replace the visible
      // history or the user's manual retry action.
    } finally {
      if (generation == _generation) _checkingHead = false;
    }
  }

  void _finishRequest() {
    if (state.hasValue) state = AsyncData(state.valueOrNull!);
    if (_refreshAfter) {
      _refreshAfter = false;
      unawaited(syncFromServer());
    }
  }

  Future<void> _sync(int count, {List<MaxMessage>? openingCache}) async {
    if (_syncing || _loadingOlder) {
      _refreshAfter = true;
      return;
    }
    final generation = _generation;
    _syncing = true;
    _cleared = false;
    _retryOlder = false;
    _failed = false;
    final cached = openingCache ?? state.valueOrNull ?? const <MaxMessage>[];
    if (openingCache == null && state.hasValue) state = AsyncData(cached);
    try {
      final repo = await ref.read(messagesRepositoryProvider.future);
      if (generation != _generation) return;
      var page = await repo.syncHistory(_chatId, count: count);
      // A recent push may already be cached above a much older conversation.
      // Bridge toward the nearest confirmed row at or below the first page,
      // without downloading a whole archive just because the chat was opened.
      int? target;
      int? previous;
      for (var extra = 0; generation == _generation; extra++) {
        _more = repo.hasEarlier(_chatId);
        _failed = repo.historyFailed(_chatId);
        if (_failed ||
            !_more ||
            _refreshAfter ||
            extra >= 2 ||
            cached.isEmpty ||
            page.isEmpty) {
          break;
        }
        final oldest = page
            .map((m) => m.timeMs)
            .reduce((a, b) => a < b ? a : b);
        target ??=
            cached.reversed
                .where((m) => (m.id ?? 0) != 0 && m.timeMs <= oldest)
                .firstOrNull
                ?.timeMs;
        if (target == null ||
            oldest <= target ||
            (previous != null && oldest >= previous)) {
          break;
        }
        previous = oldest;
        _retryOlder = true;
        page = await repo.loadOlder(_chatId, count: count);
      }
    } catch (_) {
      if (generation == _generation) _failed = true;
    } finally {
      if (generation == _generation) {
        _syncing = false;
        _finishRequest();
      }
    }
  }

  /// Открыть результат поиска из локального кэша без запроса к серверу.
  Future<void> showCachedHistory({required int limit}) async {
    if (limit > _historyLimit) _historyLimit = limit;
    await _reload();
  }

  Future<void> clearLocalHistory() async {
    final generation = ++_generation;
    _cleared = true;
    _checkingHead = false;
    _syncing = _loadingOlder = _failed = _more = false;
    _retryOlder = _refreshAfter = false;
    _historyLimit = 200;
    final repo = await ref.read(messagesRepositoryProvider.future);
    if (generation != _generation) return;
    await repo.clearLocalHistory(_chatId);
    if (generation == _generation) await _reload();
  }

  /// Подтянуть более старые сообщения. UI вызывает при скролле вверх.
  Future<void> loadOlder({int count = 50}) async {
    if (_loadingOlder || _syncing || !hasEarlier) return;
    final generation = _generation;
    _loadingOlder = true;
    _retryOlder = true;
    _failed = false;
    // Перерисуем, чтобы показать спиннер сверху.
    if (state is AsyncData<List<MaxMessage>>) {
      state = AsyncData(state.value ?? const []);
    }
    try {
      final repo = await ref.read(messagesRepositoryProvider.future);
      if (generation != _generation) return;
      final before = state.valueOrNull?.length ?? 0;
      if (before + count > _historyLimit) {
        _historyLimit = before + count;
        // Show cached rows even if the request is slow or fails. They can
        // predate an unsynced interval, so still advance the server cursor.
        await _reload();
        if (generation != _generation) return;
      }
      if (_more) {
        await repo.loadOlder(_chatId, count: count);
        if (generation != _generation) return;
        _more = repo.hasEarlier(_chatId);
        _failed = repo.historyFailed(_chatId);
        await _reload();
      }
    } catch (_) {
      if (generation == _generation) _failed = true;
    } finally {
      if (generation == _generation) {
        _loadingOlder = false;
        _finishRequest();
      }
    }
  }

  Future<void> sendTyping(bool active) async {
    final repo = await ref.read(messagesRepositoryProvider.future);
    await repo.sendTyping(_chatId, active: active);
  }

  Future<bool> retryFailed(String localId, {bool confirmHeld = false}) async {
    final repo = await ref.read(messagesRepositoryProvider.future);
    return repo.retryFailed(_chatId, localId, confirmHeld: confirmHeld);
  }

  /// Отправить сообщение с одним или несколькими вложениями. После
  /// возврата дёргает _reload() — список сообщений перерисуется.
  Future<void> sendMedia(
    List<UploadInput> inputs, {
    required Object revision,
    String text = '',
    int? replyToId,
  }) async {
    if (inputs.isEmpty) return;
    final dark = ref.read(darkChatProvider(_chatId));
    final repo = await ref.read(messagesRepositoryProvider.future);
    await dark.dispatch(
      revision: revision,
      text: text,
      inputs: inputs,
      ordinaryOnly: replyToId != null,
      deliver: (body, files) async {
        await repo.sendMedia(
          _chatId,
          files,
          text: body,
          replyToId: replyToId,
          darkBinding: dark.deliveryBinding,
        );
      },
    );
    await _reload();
  }

  /// Скачать вложение в локальный кеш. Возвращает путь к файлу или null
  /// (ошибка/нет fileId). После успеха перерисовывает чат.
  Future<String?> downloadAttach(MaxAttach a, int messageServerId) async {
    final repo = await ref.read(messagesRepositoryProvider.future);
    final path = await repo.downloadAttach(
      a,
      chatId: _chatId,
      messageId: messageServerId,
    );
    if (path != null) {
      await _reload();
    }
    return path;
  }

  /// Редактирование уже отправленного сообщения (opcode 67). Контроллер
  /// после успеха дёргает [_reload] — UI увидит новый текст и плашку «изм.».
  Future<void> editMessage(
    int messageId,
    String newText, {
    required Object revision,
  }) async {
    final dark = ref.read(darkChatProvider(_chatId));
    final existing =
        state.valueOrNull?.where((m) => m.id == messageId).firstOrNull;
    if (existing == null || isDarkMessage(existing)) {
      throw DarkChatError(uiText("Редактирование недоступно."));
    }
    final repo = await ref.read(messagesRepositoryProvider.future);
    await dark.dispatch(
      revision: revision,
      text: newText,
      ordinaryOnly: true,
      deliver: (body, _) async {
        await repo.editMessage(_chatId, messageId, body);
      },
    );
    await _reload();
  }

  /// Запросить расшифровку (opcode 202) у сервера и закешировать локально.
  /// Возвращает текст или null. UI рисует indicator на время запроса.
  Future<String?> transcribeAttach(MaxAttach a, int messageServerId) async {
    final repo = await ref.read(messagesRepositoryProvider.future);
    return repo.transcribeAttach(
      a,
      chatId: _chatId,
      messageId: messageServerId,
    );
  }
}

final chatHistoryProvider =
    AsyncNotifierProvider.family<ChatHistoryController, List<MaxMessage>, int>(
      ChatHistoryController.new,
    );
