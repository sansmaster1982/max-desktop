import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/outgoing_files.dart';
import '../../data/max/max_client.dart';
import '../../data/max/models/chat_preview.dart' show chatPreview;
import '../../data/max/models/attach.dart';
import '../../data/max/models/chat.dart';
import '../../data/max/models/forward_message.dart';
import '../../data/max/models/message.dart';
import '../../data/max/models/upload_input.dart';
import '../../data/repositories/messages_repository.dart'
    show VoiceRecordingMissing;
import '../../data/repositories/retry_file.dart' show RetryFileMissing;
import '../../state/chats_controller.dart';
import '../../state/connection_controller.dart';
import '../../state/dark_chat.dart';
import '../../state/message_pin.dart';
import '../../state/message_settings.dart';
import '../../state/providers.dart';
import '../../state/session_controller.dart';
import '../widgets/chat_input.dart';
import '../widgets/connection_banner.dart';
import '../widgets/dark_chat_bar.dart';
import '../widgets/dark_reader.dart';
import '../widgets/date_divider.dart';
import '../widgets/max_avatar.dart';
import '../widgets/media_player.dart';
import '../widgets/message_bubble.dart';
import 'calls_list_screen.dart';
import 'chat_search_screen.dart';
import 'forward_picker_screen.dart';
import 'media_gallery_screen.dart';
import 'profile_screen.dart';
import 'desktop_pane.dart';

part 'chat_file_selection.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key, required this.chatId, this.title});
  final int chatId;
  final String? title;

  @override
  ConsumerState<ChatScreen> createState() => ChatScreenState();
}

class ChatScreenState extends ConsumerState<ChatScreen> {
  final _composer = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  late final int? _ownerId;
  late final AppLifecycleListener _lifecycle;
  Timer? _previewCheck;
  Timer? _headCheck;
  bool _wasPaused = false;
  ChatSearchHit? _selection;

  final _marked = <Key>{};
  Object? _markRevision;
  bool _sendingHere = false;
  bool _forwardingSelection = false;
  void _setForwarding(bool value) {
    if (mounted) setState(() => _forwardingSelection = value);
  }

  Future<void> _sendHere(List<MessageMedia> files, Object revision) async {
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (_sendingHere || !_active(dark, revision)) return;
    final chat =
        ref
            .read(chatsListProvider)
            .valueOrNull
            ?.where((c) => c.id == widget.chatId)
            .firstOrNull;
    final name = chat?.title?.trim() ?? widget.title?.trim() ?? '';
    final title =
        chat?.isSaved == true
            ? uiText("Избранное")
            : name.isEmpty
            ? uiText("Чат {0}", [widget.chatId])
            : name;
    setState(() => _sendingHere = true);
    try {
      final sent = await sendAttachmentCopies(
        context,
        ref,
        files,
        widget.chatId,
        title,
        () => _active(dark, revision),
      );
      if (sent && _active(dark, revision)) _scrollToEnd();
    } catch (e) {
      if (mounted && _active(dark, revision)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is DarkChatError
                  ? e.message
                  : uiText("Не удалось отправить сообщение."),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingHere = false);
    }
  }

  void _mark(MaxMessage? m, Object revision) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (m == null || !identical(revision, _markRevision)) _marked.clear();
      if (m != null && !_marked.add(chatRowKey(m))) {
        _marked.remove(chatRowKey(m));
      }
      _markRevision = _marked.isEmpty ? null : revision;
    });
  }

  /// Сообщение, на которое сейчас отвечаем. null = обычный режим.
  MaxMessage? _replyTo;
  Object? _replyRevision;

  @override
  void initState() {
    super.initState();
    _ownerId = ref.read(maxClientProvider).myProfileId;
    _scroll.addListener(_onScroll);
    _startHeadChecks();
    _lifecycle = AppLifecycleListener(
      onHide: _pauseHistory,
      onPause: _pauseHistory,
      onResume: () {
        if (!_wasPaused) return;
        _wasPaused = false;
        _startHeadChecks();
        // A short trip to another client may not break the socket.
        if (mounted &&
            _canSync(ModalRoute.of(context)) &&
            ref.read(canRefreshChatsProvider)) {
          unawaited(
            ref
                .read(chatHistoryProvider(widget.chatId).notifier)
                .syncFromServer(),
          );
        }
      },
    );
    // A previously opened chat keeps its Riverpod controller, so build()
    // won't run again after an offline visit or a missed LOGIN.
    final history = chatHistoryProvider(widget.chatId);
    if (ref.exists(history)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ref.read(history).hasValue &&
            _canSync(ModalRoute.of(context)) &&
            ref.read(canRefreshChatsProvider)) {
          unawaited(ref.read(history.notifier).syncFromServer());
        }
      });
    }
  }

  void _pauseHistory() {
    _wasPaused = true;
    _previewCheck?.cancel();
    _headCheck?.cancel();
  }

  void _startHeadChecks() {
    _headCheck?.cancel();
    _headCheck = Timer.periodic(
      const Duration(seconds: 15),
      (_) => checkLatestMessage(),
    );
  }

  // A new outgoing message created in the original MAX client does not
  // always produce a push, a preview change or a socket reconnect here.
  void checkLatestMessage() {
    bool visible() =>
        mounted &&
        !_wasPaused &&
        (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ||
            defaultTargetPlatform == TargetPlatform.windows &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.inactive) &&
        _previewCheck?.isActive != true &&
        _canSync(ModalRoute.of(context)) &&
        ref.read(canRefreshChatsProvider);
    if (!visible()) return;
    unawaited(
      ref
          .read(chatHistoryProvider(widget.chatId).notifier)
          .checkForMissedMessages(visible),
    );
  }

  bool _canSync(ModalRoute<dynamic>? route) =>
      route?.isCurrent == true &&
      _ownerId != null &&
      ref.read(maxClientProvider).myProfileId == _ownerId &&
      ref.read(sessionProvider).status == SessionStatus.signedIn &&
      !ref.read(chatHistoryProvider(widget.chatId)).isLoading;

  @override
  void dispose() {
    _previewCheck?.cancel();
    _headCheck?.cancel();
    _lifecycle.dispose();
    _composer.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    // reverse:true → самые старые сообщения вверху, у maxScrollExtent.
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 80) {
      final ctrl = ref.read(chatHistoryProvider(widget.chatId).notifier);
      if (!ctrl.isLoadingOlder && !ctrl.historyFailed && ctrl.hasEarlier) {
        unawaited(ctrl.loadOlder());
      }
    }
  }

  void _scrollToEnd() {
    if (_selection != null) setState(() => _selection = null);
    // reverse:true → низ (последнее сообщение) = смещение 0.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _openProfile() async {
    final hit = await Navigator.of(context).push<ChatSearchHit>(
      MaterialPageRoute(
        builder:
            (_) => ProfileScreen(chatId: widget.chatId, title: widget.title),
      ),
    );
    await _jumpTo(hit);
  }

  Future<void> _search() async {
    await _jumpTo(await openChatSearch(context, ref, widget.chatId));
  }

  void searchFromKeyboard() {
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (dark.available &&
        !dark.enabled &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_search());
    }
  }

  void replyFromKeyboard() {
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (!dark.writable ||
        dark.enabled ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final messages = ref.read(chatHistoryProvider(widget.chatId)).valueOrNull;
    final latest =
        messages?.reversed
            .where(
              (m) =>
                  m.id != null &&
                  m.text != protectedForwardLabel &&
                  !isDarkMessage(m),
            )
            .firstOrNull;
    if (latest == null) return;
    setState(() {
      _replyTo = latest;
      _replyRevision = dark.revision;
    });
    _composer.requestFocus();
  }

  Future<void> _jumpTo(ChatSearchHit? hit) async {
    if (!mounted || hit == null) return;
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (!dark.current(hit.revision) || dark.enabled) return;
    final history = chatHistoryProvider(widget.chatId);
    bool found() =>
        ref
            .read(history)
            .valueOrNull
            ?.any((m) => chatRowKey(m) == hit.row && !isDarkMessage(m)) ==
        true;
    if (!found()) {
      try {
        await ref
            .read(history.notifier)
            .showCachedHistory(limit: hit.depth + 30);
      } catch (_) {
        if (!mounted || !dark.current(hit.revision)) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Не удалось загрузить историю"))),
        );
        return;
      }
    }
    if (!mounted || !dark.current(hit.revision)) return;
    if (!found()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(uiText("Сообщение больше недоступно"))),
      );
      return;
    }
    setState(() => _selection = hit);
  }

  Future<void> _retryMessage(MaxMessage message, DarkChat dark) async {
    final localId = message.localId;
    if (localId == null || !dark.writable || dark.enabled) return;
    final revision = dark.revision;
    final held = message.status == MessageStatus.held;
    if (held) {
      final accepted = await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              scrollable: true,
              title: Text(uiText("Отправить без шифрования?")),
              content: Text(
                uiText(
                  "Dark Message остановил повторную отправку. Это сообщение и его вложения будут отправлены в обычном режиме, когда появится связь.",
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(uiText("Отмена")),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(uiText("Отправить без шифрования")),
                ),
              ],
            ),
      );
      if (accepted != true || !mounted) return;
    }
    if (!dark.current(revision) ||
        dark.enabled ||
        ref.read(maxClientProvider).myProfileId != _ownerId) {
      return;
    }
    var queued = false;
    try {
      queued = await ref
          .read(chatHistoryProvider(widget.chatId).notifier)
          .retryFailed(localId, confirmHeld: held);
    } on RetryFileMissing {
      if (mounted && dark.current(revision)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              uiText("Не удалось проверить файл. Выберите его заново."),
            ),
          ),
        );
      }
      return;
    } on VoiceRecordingMissing {
      if (mounted && dark.current(revision)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              uiText("Запись не сохранилась. Запишите голосовое заново."),
            ),
          ),
        );
      }
      return;
    } catch (_) {
      // Do not show storage diagnostics or the message contents.
    }
    if (!queued && mounted && dark.current(revision)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uiText(
              "Не удалось повторить отправку. Проверьте соединение и попробуйте ещё раз.",
            ),
          ),
        ),
      );
    }
  }

  Future<void> _onMessageLongPress(
    MaxMessage m, {
    Offset? anchor,
    bool more = false,
    MaxAttach? file,
    VoidCallback? open,
  }) async {
    final dark = ref.read(darkChatProvider(widget.chatId));
    final revision = dark.revision;
    if (!dark.writable) return;
    final ordinary =
        !dark.enabled && !isDarkMessage(m) && m.text != protectedForwardLabel;
    final packet = isDarkText(m.text);
    final desktop = anchor != null;
    final media = MessageMedia(
      widget.chatId,
      m.id,
      file == null ? m.attaches : [file],
    );
    final pinned =
        desktop &&
        ordinary &&
        m.id != null &&
        ref.read(messagePinProvider(widget.chatId)).valueOrNull == m.id;
    final canSave = media.available.isNotEmpty;
    final canSendFiles = _canSendFiles(m, dark);
    final canShare = canSendFiles && OutgoingFiles.supported;
    if (!more &&
        anchor == null &&
        _canSelect(m, dark) &&
        !packet &&
        DesktopPane.maybeOf(context) == null) {
      _mark(m, revision);
      return;
    }
    if (!ordinary && m.text.isEmpty && !canSave && !canSendFiles) return;
    final canEdit =
        ordinary &&
        m.direction == MessageDirection.outgoing &&
        m.id != null &&
        m.text != forwardLabel &&
        !m.text.startsWith('$forwardLabel\n');
    final choices = <(String, IconData, String)>[
      if (ordinary) ('reply', Icons.reply_outlined, uiText("Ответить")),
      if (canSendFiles) ...[
        ('here', Icons.send_outlined, uiText("Отправить в этот чат")),
        ('another', Icons.forward_outlined, uiText("Переслать в другой чат")),
      ] else if (ordinary)
        ('forward', Icons.forward_outlined, uiText("Переслать")),
      if (file != null && open != null)
        ('open', Icons.insert_drive_file_outlined, uiText("Открыть файл")),
      if (file != null)
        ('saveFile', Icons.file_download_outlined, uiText("Сохранить файл как"))
      else if (canSave)
        ('save', Icons.save_alt, uiText("Сохранить копию")),
      if (file != null &&
          (file.type == MaxAttachType.file || file.localPath != null))
        (
          'reveal',
          Icons.folder_open_outlined,
          uiText("Показать на компьютере"),
        ),
      if (canShare) ('share', Icons.share_outlined, uiText("Поделиться")),
      if (m.text.isNotEmpty)
        (
          'copy',
          Icons.copy,
          packet ? uiText("Копировать шифртекст") : uiText("Копировать"),
        ),
      if (packet)
        (
          'read',
          Icons.key,
          dark.canResume
              ? uiText("Открыть сообщение")
              : uiText("Открыть по паролю"),
        ),
      if (canEdit && file == null)
        ('edit', Icons.edit_outlined, uiText("Редактировать")),
      if (desktop && ordinary && _confirmed(m))
        (
          'pin',
          Icons.push_pin_outlined,
          pinned ? uiText("Открепить") : uiText("Закрепить"),
        ),
      if (desktop && _confirmed(m))
        (
          'unread',
          Icons.mark_chat_unread_outlined,
          uiText("Отметить непрочитанным"),
        ),
      if ((desktop || packet || !more) && _canSelect(m, dark))
        ('select', Icons.check_circle_outline_rounded, uiText("Выбрать")),
    ];
    final String? action;
    if (anchor != null) {
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      final point = overlay.globalToLocal(anchor);
      action = await showMenu<String>(
        context: context,
        useRootNavigator: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        constraints: const BoxConstraints(minWidth: 246, maxWidth: 326),
        color: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        position: RelativeRect.fromRect(
          point & const Size(1, 1),
          Offset.zero & overlay.size,
        ),
        items: [
          for (final (value, icon, label) in choices)
            PopupMenuItem(
              value: value,
              height: 38,
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 19,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(label)),
                ],
              ),
            ),
        ],
      );
    } else {
      action = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder:
            (ctx) => SafeArea(
              child: ListView(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                children: [
                  for (final (value, icon, label) in choices)
                    ListTile(
                      leading: Icon(icon),
                      title: Text(label),
                      onTap: () => Navigator.pop(ctx, value),
                    ),
                ],
              ),
            ),
      );
    }
    if (!mounted || action == null || !_active(dark, revision)) return;
    if (action == 'open' && open != null) {
      open();
      return;
    }
    if (file != null && (action == 'reveal' || action == 'saveFile')) {
      await media.desktopAction(
        context,
        ref,
        file,
        reveal: action == 'reveal',
        current: () => _active(dark, revision),
      );
      return;
    }
    if (action == 'select' && _canSelect(m, dark)) {
      _mark(m, revision);
      return;
    }
    if (canSendFiles && (action == 'here' || action == 'another')) {
      // The attachment under the pointer may be only one file in an album.
      if (action == 'here') {
        await _sendHere([media], revision);
      } else {
        _pickFileTarget([media], revision);
      }
      return;
    }
    if (action == 'forward') {
      _forwardFiles([m], revision);
      return;
    }
    if ((action == 'pin' && ordinary || action == 'unread') && _confirmed(m)) {
      final ok =
          action == 'pin'
              ? await ref
                  .read(messagePinProvider(widget.chatId).notifier)
                  .set(pinned ? null : m.id)
              : await ref
                  .read(chatsListProvider.notifier)
                  .markUnread(widget.chatId, m.id!);
      if (mounted && _active(dark, revision)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok ? uiText("Готово") : uiText("Сообщение больше недоступно"),
            ),
          ),
        );
      }
      return;
    }
    if (action == 'share' && canShare) {
      await shareMessageFiles(context, ref, [
        media,
      ], current: () => mounted && dark.current(revision) && dark.writable);
      return;
    }
    if (action == 'save' && canSave) {
      await media.choose(context, ref, () => mounted && dark.current(revision));
      return;
    }
    if (action == 'read' && packet) {
      await showDarkReader(context, dark: dark, packet: m.text);
      return;
    }
    if (!ordinary && action != 'copy') return;
    if (action == 'reply') {
      if (m.id == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              uiText("Нельзя ответить: сообщение ещё не подтверждено сервером"),
            ),
          ),
        );
        return;
      }
      setState(() {
        _replyTo = m;
        _replyRevision = revision;
      });
      if (anchor != null) _composer.requestFocus();
    } else if (action == 'copy') {
      await _copyToClipboard(m.text);
    } else if (action == 'edit') {
      await _showEditDialog(m, revision);
    }
  }

  Future<void> _showEditDialog(MaxMessage m, Object revision) async {
    final messageId = m.id;
    if (messageId == null) return;
    final controller = TextEditingController(text: m.text);
    final newText = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            titlePadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            actionsPadding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            title:
                MediaQuery.sizeOf(ctx).height -
                            MediaQuery.viewInsetsOf(ctx).bottom <
                        250
                    ? null
                    : Text(
                      uiText("Редактировать"),
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
            semanticLabel: uiText("Редактировать сообщение"),
            content: TextField(
              controller: controller,
              autofocus: true,
              maxLines: 4,
              minLines: 1,
              decoration: InputDecoration(hintText: uiText("Новый текст")),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText("Отмена")),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, controller.text),
                child: Text(uiText("Сохранить")),
              ),
            ],
          ),
    );
    if (!mounted) return;
    if (newText == null) return;
    final trimmed = newText.trim();
    if (trimmed.isEmpty || trimmed == m.text) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(chatHistoryProvider(widget.chatId).notifier)
          .editMessage(messageId, trimmed, revision: revision);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(uiText("Не удалось отредактировать сообщение.")),
        ),
      );
    }
  }

  Future<bool> _copyToClipboard(String text) async {
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      copied = true;
    } on PlatformException {
      // Leave the selection intact so a failed copy can be retried.
    } on MissingPluginException {
      // The current runtime does not have a clipboard.
    }
    if (!mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          copied
              ? uiText("Скопировано")
              : uiText("Не удалось скопировать текст."),
        ),
      ),
    );
    return copied;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(chatHistoryProvider(widget.chatId));
    final canRefresh = ref.watch(canRefreshChatsProvider);
    final ctrl = ref.read(chatHistoryProvider(widget.chatId).notifier);
    // Контроллеры истории остаются в кэше даже после закрытия чата.
    // Только видимый экран догружает пропущенные сообщения после LOGIN.
    final route = ModalRoute.of(context);
    ref.listen(connectionStateProvider, (previous, next) {
      if (previous?.valueOrNull != MaxConnectionState.reconnecting ||
          next.valueOrNull != MaxConnectionState.connected ||
          _wasPaused ||
          !_canSync(route)) {
        return;
      }
      unawaited(ctrl.syncFromServer());
    });
    // A contact may be opened before the server supplies its dialog ID.
    // A late binding can arrive with only a text preview and no push.
    ref.listen(
      chatsListProvider.select(
        (v) => v.valueOrNull?.where((c) => c.id == widget.chatId).firstOrNull,
      ),
      (previous, next) {
        if (next == null ||
            next.isHidden ||
            next.serverChatId == null ||
            _wasPaused ||
            !_canSync(route) ||
            !ref.read(canRefreshChatsProvider)) {
          return;
        }
        if (next.serverChatId != previous?.serverChatId) {
          _previewCheck?.cancel();
          if (!ctrl.syncing) unawaited(ctrl.syncFromServer());
          return;
        }
        final time = next.lastMessageTimeMs;
        if (time == null || time <= (previous?.lastMessageTimeMs ?? 0)) return;
        // The list can receive a preview without a MESSAGE push. Give the
        // normal push time to reach SQLite, then fetch the actual message.
        _previewCheck?.cancel();
        _previewCheck = Timer(const Duration(milliseconds: 350), () {
          if (!mounted ||
              _wasPaused ||
              !_canSync(route) ||
              !ref.read(canRefreshChatsProvider)) {
            return;
          }
          final chat =
              ref
                  .read(chatsListProvider)
                  .valueOrNull
                  ?.where((c) => c.id == widget.chatId)
                  .firstOrNull;
          if (chat == null ||
              chat.isHidden ||
              chat.serverChatId != next.serverChatId ||
              chat.lastMessageTimeMs != time) {
            return;
          }
          final rows = ref.read(chatHistoryProvider(widget.chatId)).valueOrNull;
          if (rows == null || rows.any((m) => m.timeMs == time)) return;
          unawaited(ctrl.syncFromServer());
        });
      },
    );
    final dark = ref.watch(darkChatProvider(widget.chatId));
    final sendOnEnter = ref.watch(sendOnEnterProvider);
    final showTyping = ref.watch(showTypingProvider);
    final revision = dark.revision;
    final pane = DesktopPane.maybeOf(context);
    final onDesktop =
        pane != null || Theme.of(context).platform == TargetPlatform.windows;
    final pin =
        onDesktop && !dark.enabled && dark.writable
            ? ref.watch(messagePinProvider(widget.chatId)).valueOrNull
            : null;
    final marked =
        identical(revision, _markRevision) &&
                dark.writable &&
                _marked.isNotEmpty
            ? (async.valueOrNull ?? const <MaxMessage>[])
                .where(
                  (m) => _marked.contains(chatRowKey(m)) && _canSelect(m, dark),
                )
                .toList()
            : const <MaxMessage>[];
    final selecting = marked.isNotEmpty && marked.length == _marked.length;
    if (_marked.isNotEmpty && !selecting) {
      final stale = _markRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(stale, _markRevision)) _mark(null, revision);
      });
    }
    final reply =
        !dark.enabled && identical(_replyRevision, revision) ? _replyTo : null;
    final chat =
        ref.watch(
          chatsListProvider.select(
            (v) =>
                v.valueOrNull?.where((c) => c.id == widget.chatId).firstOrNull,
          ),
        ) ??
        MaxChat(
          id: widget.chatId,
          title: widget.title,
          peerUserId: ref.watch(dialogPeerHintProvider(widget.chatId)),
        );
    final title =
        chat.isSaved
            ? uiText("Избранное")
            : chat.title?.trim().isNotEmpty == true
            ? chat.title!.trim()
            : uiText("Чат {0}", [widget.chatId]);
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final canCall = canCallChat(chat);
    final media = MediaQuery.of(context);
    final visible =
        media.size.height - media.padding.vertical - media.viewInsets.bottom;
    final inToolbar = visible < 258;
    final compact = inToolbar || (visible < 430 && media.viewInsets.bottom > 0);
    final protection = DarkChatBar(
      dark: dark,
      chat: chat,
      compact: compact,
      retry: () => ref.invalidate(darkChatProvider(widget.chatId)),
    );
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) _mark(null, revision);
      },
      child: Scaffold(
        backgroundColor:
            Theme.of(context).brightness == Brightness.dark
                ? const Color(0xff111419)
                : const Color(0xffdeedfa),
        appBar:
            selecting
                ? _selectionBar(marked, dark, revision)
                : AppBar(
                  leadingWidth: 44,
                  titleSpacing: 0,
                  actionsIconTheme: IconThemeData(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: InkWell(
                    onTap: _openProfile,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!narrow)
                            MaxAvatar(
                              radius: 18,
                              saved: chat.isSaved,
                              name: title.characters.first,
                              url: chat.avatarUrl,
                              seed: chat.peerUserId ?? chat.id,
                            ),
                          if (!narrow) const SizedBox(width: 10),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (chat.isGroup &&
                                    !inToolbar &&
                                    media.textScaler.scale(16) <= 24)
                                  Text(
                                    chat.isChannel
                                        ? uiText("Канал")
                                        : uiText("Группа"),
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions:
                      inToolbar
                          ? [
                            if (reply != null)
                              SizedBox(
                                width: media.size.width * .28,
                                child: _replyChip(reply, compact: true),
                              ),
                            SizedBox(
                              width: (media.size.width * .40).clamp(
                                124.0,
                                240.0,
                              ),
                              child: protection,
                            ),
                          ]
                          : [
                            if (canCall)
                              IconButton(
                                tooltip: uiText("Видеозвонок"),
                                onPressed:
                                    () => showMaxCall(
                                      context,
                                      chat: chat,
                                      video: true,
                                    ),
                                icon: Icon(
                                  Icons.videocam_outlined,
                                  semanticLabel: uiText("Видеозвонок"),
                                ),
                              ),
                            if (canCall)
                              IconButton(
                                tooltip: uiText("Аудиозвонок"),
                                onPressed:
                                    () => showMaxCall(
                                      context,
                                      chat: chat,
                                      video: false,
                                    ),
                                icon: Icon(
                                  Icons.call_outlined,
                                  semanticLabel: uiText("Аудиозвонок"),
                                ),
                              ),
                            if (!canCall && dark.available && !dark.enabled)
                              IconButton(
                                tooltip: uiText("Поиск в чате"),
                                icon: const Icon(Icons.search_rounded),
                                onPressed: _search,
                              ),
                            PopupMenuButton<String>(
                              tooltip: uiText("Действия чата"),
                              onSelected: (v) {
                                if (v == 'media') {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder:
                                          (_) => MediaGalleryScreen(
                                            chatId: widget.chatId,
                                          ),
                                    ),
                                  );
                                } else if (v == 'sync' &&
                                    ref.read(canRefreshChatsProvider)) {
                                  ctrl.syncFromServer();
                                } else if (v == 'search') {
                                  _search();
                                } else if (v == 'profile') {
                                  _openProfile();
                                }
                              },
                              itemBuilder:
                                  (_) => [
                                    PopupMenuItem(
                                      value: 'profile',
                                      child: Text(uiText("Профиль")),
                                    ),
                                    if (dark.available && !dark.enabled)
                                      PopupMenuItem(
                                        value: 'search',
                                        child: Text(uiText("Поиск в чате")),
                                      ),
                                    PopupMenuItem(
                                      value: 'media',
                                      child: Text(uiText("Медиа чата")),
                                    ),
                                    if (canRefresh)
                                      PopupMenuItem(
                                        value: 'sync',
                                        child: Text(uiText("Обновить")),
                                      ),
                                  ],
                            ),
                          ],
                ),
        body: LayoutBuilder(
          builder: (context, limits) {
            // Keep the composer and its send button above the keyboard. Extra lines
            // scroll inside the editor without detaching the draft or its focus.
            final bars =
                inToolbar
                    ? 0.0
                    : (pin == null ? 0.0 : 48.0) +
                        (compact ? 48.0 : 72.0) +
                        (reply == null
                            ? 0.0
                            : compact
                            ? 48.0
                            : 76.0);
            // The editor has 12 dp of outer and 24 dp of inner vertical padding.
            // Give it whole lines, so an extra fragment isn't visible at the top.
            const padding = 36.0;
            final line = (media.textScaler.scale(16) * 1.32).ceilToDouble();
            final space = limits.maxHeight - bars - 52;
            final lines = ((space - padding) / line).floor().clamp(1, 5);
            final inputHeight = (padding + lines * line)
                .clamp(60.0, 256.0)
                .clamp(0.0, limits.maxHeight);
            final bannerHeight = (limits.maxHeight - bars - inputHeight).clamp(
              0.0,
              84.0,
            );
            return Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: bannerHeight),
                  child: const SingleChildScrollView(
                    primary: false,
                    child: ConnectionBanner(),
                  ),
                ),
                if (!inToolbar && !selecting) protection,
                if (_sendingHere) const LinearProgressIndicator(minHeight: 2),
                if (!inToolbar && !selecting && pin != null)
                  _pinnedBar(pin, async.valueOrNull ?? [], dark, revision),
                Expanded(
                  child: async.when(
                    data: (msgs) {
                      if (msgs.isEmpty) {
                        if (ctrl.syncing || ctrl.isLoadingOlder) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        if (ctrl.historyFailed || ctrl.hasEarlier) {
                          return Center(child: _earlierMessages(ctrl));
                        }
                        return Center(
                          child: Text(uiText("Сообщений пока нет")),
                        );
                      }
                      return _buildList(msgs, ctrl, dark, selecting: selecting);
                    },
                    loading:
                        () => const Center(child: CircularProgressIndicator()),
                    error:
                        (e, _) =>
                            Center(child: Text(uiText("Ошибка: {0}", [e]))),
                  ),
                ),
                if (!selecting && reply != null && !inToolbar)
                  _replyChip(reply, compact: compact),
                if (selecting) _selectionFooter(marked, dark, revision),
                Offstage(
                  key: const ValueKey('chatInputMount'),
                  offstage: selecting,
                  child: ExcludeFocus(
                    excluding: selecting,
                    child: ConstrainedBox(
                      key: const ValueKey('chatComposer'),
                      constraints: BoxConstraints(maxHeight: inputHeight),
                      child: ChatInput(
                        // Recreate the controller and undo history when the key,
                        // account, chat or protection mode changes.
                        key: ObjectKey(revision),
                        desktopDraft: dark.desktopDraft,
                        focusNode: _composer,
                        onVoiceStart: () => stopChatAudio(ref),
                        sendOnEnter: sendOnEnter,
                        protected: dark.enabled,
                        enabled: dark.writable,
                        onProtectedDraftChanged: (active) {
                          if (active) {
                            unawaited(dark.prepareText(revision));
                          } else {
                            dark.cancelPreparation(revision);
                          }
                        },
                        onSend: (text) async {
                          // Consume the reply once, even if the next send
                          // happens before a rebuild or network acknowledgement.
                          final quote =
                              identical(_replyRevision, revision)
                                  ? _replyTo
                                  : null;
                          if (quote != null) setState(() => _replyTo = null);
                          // Show the local pending row without waiting for
                          // a server acknowledgement or scrolling twice.
                          _scrollToEnd();
                          await ctrl.send(
                            text,
                            revision: revision,
                            replyToId: quote?.id,
                            replyToPreview:
                                quote == null ? null : _quote(quote),
                          );
                        },
                        onTypingChanged:
                            dark.enabled || !showTyping
                                ? null
                                : (active) => ctrl.sendTyping(active),
                        onAttach: (inputs) async {
                          await ctrl.sendMedia(
                            inputs,
                            revision: revision,
                            replyToId: reply?.id,
                          );
                          if (mounted && dark.current(revision)) {
                            if (_replyTo == reply) {
                              setState(() => _replyTo = null);
                            }
                            _scrollToEnd();
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _earlierMessages(ChatHistoryController ctrl) {
    final failed = ctrl.historyFailed;
    return SingleChildScrollView(
      primary: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (failed) Text(uiText("Не удалось загрузить историю")),
          TextButton.icon(
            onPressed: () => failed ? ctrl.retryHistory() : ctrl.loadOlder(),
            icon: Icon(failed ? Icons.refresh : Icons.expand_less),
            label: Text(
              failed
                  ? uiText("Загрузить историю ещё раз")
                  : uiText("Загрузить предыдущие сообщения"),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList(
    List<MaxMessage> msgs,
    ChatHistoryController ctrl,
    DarkChat dark, {
    required bool selecting,
  }) {
    // Item'ы в прямом порядке (старые→новые) с date-дивайдерами, затем
    // разворачиваем и рисуем reverse:true — список открывается ВНИЗУ (на
    // последнем сообщении) без ручного скролла и корректно на длинной истории.
    final forward = <_ListItem>[];
    DateTime? prevDay;
    for (final m in msgs) {
      final t = DateTime.fromMillisecondsSinceEpoch(m.timeMs);
      final day = DateTime(t.year, t.month, t.day);
      if (prevDay == null || day != prevDay) {
        forward.add(_ListItem.divider(day));
        prevDay = day;
      }
      forward.add(_ListItem.message(m));
    }
    final items = forward.reversed.toList();
    // Спиннер догрузки старых — вверху (в reverse это наибольший индекс).
    if (ctrl.isLoadingOlder ||
        ctrl.syncing ||
        ctrl.historyFailed ||
        ctrl.hasEarlier) {
      items.add(const _ListItem.spinner());
    }
    // Preserve already-decrypted visible rows as new messages arrive.
    final positions = <Key, int>{};
    for (var i = 0; i < items.length; i++) {
      final m = items[i].message;
      if (m != null) positions[chatRowKey(m)] = i;
    }
    final selection = _selection;
    final target =
        selection != null && dark.current(selection.revision) && !dark.enabled
            ? positions[selection.row]
            : null;

    Widget buildItem(BuildContext context, int i) {
      final it = items[i];
      switch (it.kind) {
        case _ItemKind.spinner:
          if (!ctrl.isLoadingOlder && !ctrl.syncing) {
            return _earlierMessages(ctrl);
          }
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        case _ItemKind.divider:
          return DateDivider(date: it.date!);
        case _ItemKind.message:
          final m = it.message!;
          final revision = dark.revision;
          final canMark = selecting && _canSelect(m, dark);
          final selected = selecting && _marked.contains(chatRowKey(m));
          final message = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap:
                canMark && !_forwardingSelection
                    ? () => _mark(m, revision)
                    : null,
            onLongPress: selecting ? null : () => _onMessageLongPress(m),
            onSecondaryTapUp:
                (DesktopPane.maybeOf(context) == null &&
                        Theme.of(context).platform != TargetPlatform.windows)
                    ? null
                    : selecting
                    ? canMark && !_forwardingSelection
                        ? (_) => _mark(m, revision)
                        : null
                    : (details) =>
                        _onMessageLongPress(m, anchor: details.globalPosition),
            child: ColoredBox(
              color:
                  selected || i == target
                      ? Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: .15)
                      : Colors.transparent,
              child: Row(
                children: [
                  if (selecting)
                    SizedBox(
                      width: 40,
                      child:
                          canMark
                              ? Semantics(
                                checked: selected,
                                label: uiText("Выбрать"),
                                child: Icon(
                                  selected
                                      ? Icons.check_circle
                                      : Icons.radio_button_unchecked,
                                  size: 23,
                                  color:
                                      selected
                                          ? Theme.of(
                                            context,
                                          ).colorScheme.primary
                                          : Theme.of(
                                            context,
                                          ).colorScheme.outline,
                                ),
                              )
                              : null,
                    ),
                  Expanded(
                    child: IgnorePointer(
                      ignoring: selecting,
                      child: MessageBubble(
                        dark: dark,
                        message: m,
                        chatId: widget.chatId,
                        messageServerId: m.id,
                        videoLinks:
                            !selecting &&
                                    dark.writable &&
                                    _canSendFiles(m, dark) &&
                                    !isDarkMessage(m) &&
                                    m.text != protectedForwardLabel
                                ? (
                                  jump: () {
                                    if (_active(dark, revision)) {
                                      _jumpTo((
                                        row: chatRowKey(m),
                                        depth: i + 1,
                                        revision: revision,
                                      ));
                                    }
                                  },
                                  forward: () {
                                    if (mounted) _forwardFiles([m], revision);
                                  },
                                )
                                : null,
                        onFileMenu:
                            !selecting &&
                                    (DesktopPane.maybeOf(context) != null ||
                                        Theme.of(context).platform ==
                                            TargetPlatform.windows)
                                ? (item, point, open) => _onMessageLongPress(
                                  m,
                                  anchor: point,
                                  file: item,
                                  open: open,
                                )
                                : null,
                        onRetry:
                            (m.status == MessageStatus.failed ||
                                        m.status == MessageStatus.held) &&
                                    m.localId != null &&
                                    dark.writable &&
                                    !dark.enabled
                                ? () => _retryMessage(m, dark)
                                : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
          if (selecting ||
              !dark.writable ||
              dark.enabled ||
              isDarkMessage(m) ||
              m.id == null) {
            return KeyedSubtree(key: chatRowKey(m), child: message);
          }
          return Dismissible(
            key: chatRowKey(m),
            direction: DismissDirection.endToStart,
            dismissThresholds: const {DismissDirection.endToStart: .22},
            background: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Icon(
                  Icons.reply_rounded,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            confirmDismiss: (_) async {
              if (mounted &&
                  dark.current(revision) &&
                  dark.writable &&
                  !dark.enabled &&
                  !isDarkMessage(m)) {
                setState(() {
                  _replyTo = m;
                  _replyRevision = revision;
                });
              }
              return false;
            },
            child: message,
          );
      }
    }

    if (target == null || isDarkMessage(items[target].message!)) {
      return ListView.builder(
        findChildIndexCallback: (key) => positions[key],
        controller: _scroll,
        // Offscreen bubbles otherwise queue costly reads ahead of visible text.
        cacheExtent: dark.unlocked ? 0.0 : null,
        reverse: true,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: items.length,
        itemBuilder: buildItem,
      );
    }
    // Позиция задаётся центром двух списков. Длинные реплики, даты и
    // изображения не требуют расчёта высоты всех предыдущих сообщений.
    const center = ValueKey('chat-search-anchor');
    return Stack(
      children: [
        CustomScrollView(
          key: ObjectKey(selection),
          controller: _scroll,
          reverse: true,
          center: center,
          anchor: .35,
          slivers: [
            SliverList.builder(
              itemCount: target,
              itemBuilder: (context, i) => buildItem(context, target - 1 - i),
            ),
            SliverList.builder(
              key: center,
              itemCount: items.length - target,
              itemBuilder: (context, i) => buildItem(context, target + i),
            ),
          ],
        ),
        Positioned(
          bottom: 8,
          right: 12,
          child: FloatingActionButton.small(
            heroTag: null,
            tooltip: uiText("К последним сообщениям"),
            onPressed: _scrollToEnd,
            child: const Icon(Icons.keyboard_arrow_down),
          ),
        ),
      ],
    );
  }

  Widget _replyChip(MaxMessage m, {bool compact = false}) {
    final scheme = Theme.of(context).colorScheme;
    final label = _quote(m);
    final preview = label.length > 80 ? '${label.substring(0, 80)}...' : label;
    return Container(
      color: scheme.surfaceContainerHighest,
      padding:
          compact
              ? const EdgeInsets.only(left: 8)
              : const EdgeInsets.fromLTRB(12, 6, 8, 6),
      child: Row(
        children: [
          Icon(Icons.reply, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!compact)
                  Text(
                    uiText("Ответ на:"),
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurface),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: uiText("Отменить ответ"),
            icon: const Icon(Icons.close),
            onPressed: () => setState(() => _replyTo = null),
          ),
        ],
      ),
    );
  }
}

enum _ItemKind { spinner, divider, message }

class _ListItem {
  const _ListItem._(this.kind, {this.date, this.message});
  const _ListItem.spinner() : this._(_ItemKind.spinner);
  _ListItem.divider(DateTime d) : this._(_ItemKind.divider, date: d);
  _ListItem.message(MaxMessage m) : this._(_ItemKind.message, message: m);
  final _ItemKind kind;
  final DateTime? date;
  final MaxMessage? message;
}
