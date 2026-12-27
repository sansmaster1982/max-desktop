import 'package:flutter/material.dart';
import 'package:record/record.dart';

import '../../data/max/models/message.dart';
import '../../l10n/strings.dart';
import '../widgets/date_divider.dart';
import '../widgets/draft_editing.dart';
import '../widgets/message_bubble.dart';
import '../widgets/voice_recorder_panel.dart';
import 'demo_attachment.dart';
import 'demo_attachment_view.dart';
import 'demo_profile.dart';

class DemoChatScreen extends StatefulWidget {
  const DemoChatScreen({
    super.key,
    required this.profile,
    required this.chat,
    this.sendOnEnter = true,
    this.pickAttachment = pickDemoAttachment,
    this.createRecorder = AudioRecorder.new,
  });

  final DemoProfile profile;
  final DemoChat chat;
  final bool sendOnEnter;
  final Future<DemoAttachment?> Function() pickAttachment;
  final AudioRecorder Function() createRecorder;

  @override
  State<DemoChatScreen> createState() => _DemoChatScreenState();
}

enum _Action { reply, edit, forward }

class _DemoChatScreenState extends State<DemoChatScreen> {
  DemoProfile get profile => widget.profile;
  DemoChat get chat => widget.chat;
  final _draft = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _voice = ValueNotifier(VoiceGesture.handsFree);
  MaxMessage? _reply;
  String? _query;
  bool _sending = false;
  bool _recording = false;
  Future<void> _tail = Future.value();
  int _sendingTexts = 0;
  bool get _busy => _sending || _recording || _sendingTexts != 0;

  @override
  void dispose() {
    _voice.dispose();
    _draft.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _notice(String text) {
    _messenger.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _send() async {
    final text = _draft.text.trim();
    if (text.isEmpty ||
        _sending ||
        _recording ||
        (chat.protected && profile.locked)) {
      return;
    }
    final target = chat;
    final account = profile;
    final reply = _reply;
    final protected = target.protected;
    setState(() {
      _sendingTexts++;
      _reply = null;
      _draft.clear();
    });
    final next = _tail.then((_) async {
      if (target.protected != protected || (protected && account.locked)) {
        return;
      }
      await account.send(target, text, replyTo: reply);
    });
    _tail = next.catchError((Object _) {});
    try {
      await next;
      if (!mounted) return;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (_) {
      if (!mounted) return;
      if (_draft.text.isEmpty &&
          target.protected == protected &&
          !account.locked) {
        _draft.text = text;
      }
      _notice(uiText('Не удалось отправить сообщение.'));
    } finally {
      if (mounted) setState(() => _sendingTexts--);
    }
  }

  bool get _canAttach =>
      mounted && ModalRoute.isCurrentOf(context) == true && !chat.protected;

  void _sendAttachment(DemoAttachment item) {
    bool sent = false;
    try {
      if (!_canAttach) return;
      sent = profile.sendAttachment(chat, item, replyTo: _reply);
      if (sent) {
        setState(() => _reply = null);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    } on DemoAttachmentError catch (e) {
      _notice(e.message);
    } finally {
      if (!sent) item.dispose();
    }
  }

  Future<void> _attach() async {
    if (_busy || !_canAttach) return;
    _focus.unfocus();
    setState(() => _sending = true);
    DemoAttachment? pending;
    try {
      pending = await widget.pickAttachment();
      if (!mounted || pending == null || !_canAttach) return;
      final confirmed = await showDemoAttachment(
        context,
        pending,
        confirm: true,
      );
      if (confirmed == true) {
        _sendAttachment(pending);
        pending = null;
      }
    } on DemoAttachmentError catch (e) {
      if (mounted) _notice(e.message);
    } catch (_) {
      if (mounted) {
        _notice(
          uiText('Не удалось открыть выбранные файлы. Попробуйте ещё раз.'),
        );
      }
    } finally {
      pending?.dispose();
      if (mounted) setState(() => _sending = false);
    }
  }

  void _record() {
    if (_busy || !_canAttach || _draft.text.trim().isNotEmpty) return;
    _focus.unfocus();
    setState(() => _recording = true);
  }

  Future<void> _protection() async {
    if (_busy) return;
    _focus.unfocus();
    final enable = !chat.protected;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: const Text('Dark Message'),
            content: Text(
              [
                uiText('Учебный пароль создаётся автоматически.'),
                uiText(
                  'В учебном режиме Dark Message доступен только для текста.',
                ),
                uiText('Ответы, пересылка и правка недоступны в Dark Message.'),
                if (!enable && _draft.text.isNotEmpty)
                  uiText('При выключении шифрования черновик удалится.'),
              ].join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText('Отмена')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(enable ? uiText('Включить') : uiText('Выключить')),
              ),
            ],
          ),
    );
    if (!mounted || confirmed != true) return;
    _reply = null;
    if (enable) {
      profile.setLocked(false);
    } else {
      _draft.clear();
    }
    profile.setProtected(chat, enable);
  }

  Future<void> _actions(MaxMessage message) async {
    if (_busy) return;
    if (profile.isProtected(message) || chat.protected) {
      _notice(uiText('Ответы, пересылка и правка недоступны в Dark Message.'));
      return;
    }
    _focus.unfocus();
    final choice = await showModalBottomSheet<_Action>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder:
          (ctx) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in [
                  (_Action.reply, Icons.reply, uiText('Ответить')),
                  if (message.direction == MessageDirection.outgoing &&
                      profile.attachmentFor(message) == null)
                    (
                      _Action.edit,
                      Icons.edit_outlined,
                      uiText('Редактировать'),
                    ),
                  (_Action.forward, Icons.forward, uiText('Переслать')),
                ])
                  ListTile(
                    leading: Icon(item.$2),
                    title: Text(item.$3),
                    onTap: () => Navigator.pop(ctx, item.$1),
                  ),
              ],
            ),
          ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _Action.reply:
        setState(() {
          _query = null;
          _reply = message;
        });
        _focus.requestFocus();
      case _Action.edit:
        await _edit(message);
      case _Action.forward:
        await _forward(message);
    }
  }

  Future<void> _edit(MaxMessage message) async {
    var draft = message.text;
    final text = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(uiText('Редактировать сообщение')),
            content: TextFormField(
              initialValue: draft,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              enableIMEPersonalizedLearning: false,
              onChanged: (value) => draft = value,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText('Отмена')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, draft.trim()),
                child: Text(uiText('Сохранить')),
              ),
            ],
          ),
    );
    if (!mounted || text == null || text.isEmpty || text == message.text) {
      return;
    }
    try {
      await profile.edit(chat, message, text);
      if (mounted && _reply == message) setState(() => _reply = null);
    } catch (_) {
      _notice(uiText('Не удалось отредактировать сообщение.'));
    }
  }

  Future<void> _forward(MaxMessage message) async {
    final target = await showDialog<DemoChat>(
      context: context,
      builder:
          (ctx) => SimpleDialog(
            title: Text(uiText('Переслать в')),
            children: [
              for (final other in profile.chats)
                if (other != chat)
                  ListTile(
                    enabled: !other.protected,
                    title: Text(other.title),
                    trailing:
                        other.protected ? const Icon(Icons.lock_outline) : null,
                    subtitle:
                        other.protected
                            ? Text(
                              uiText(
                                'Пересылка недоступна для защищённых чатов.',
                              ),
                            )
                            : null,
                    onTap: () => Navigator.pop(ctx, other),
                  ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText('Отмена')),
              ),
            ],
          ),
    );
    if (!mounted || target == null || target.protected) return;
    try {
      await profile.forward(target, message);
      _notice(uiText('Переслано в «{0}»', [target.title]));
    } catch (_) {
      _notice(uiText('Пересылка этого сообщения недоступна.'));
    }
  }

  Widget _messages() {
    final query = _query?.trim().toLowerCase() ?? '';
    final messages =
        query.isEmpty
            ? chat.messages
            : chat.messages
                .where(
                  (m) =>
                      !profile.isProtected(m) &&
                      m.text.toLowerCase().contains(query),
                )
                .toList();
    if (messages.isEmpty) {
      return Center(
        child: Text(
          query.isEmpty
              ? uiText('Сообщений пока нет')
              : uiText('Ничего не найдено'),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final i = messages.length - 1 - index;
        final message = messages[i];
        final attachment = profile.attachmentFor(message);
        final date = DateTime.fromMillisecondsSinceEpoch(message.timeMs);
        final divider =
            i == 0 ||
            !DateUtils.isSameDay(
              date,
              DateTime.fromMillisecondsSinceEpoch(messages[i - 1].timeMs),
            );
        return Column(
          children: [
            if (divider) DateDivider(date: date),
            if (attachment != null)
              DemoAttachmentBubble(
                key: ValueKey('demoAttachment-${message.id}'),
                item: attachment,
                message: message,
                onOpen: () {
                  if (_busy || !_canAttach) return;
                  _focus.unfocus();
                  showDemoAttachment(context, attachment);
                },
                onActions: () => _actions(message),
              )
            else
              InkWell(
                onTap: () => _actions(message),
                onLongPress: () => _actions(message),
                onSecondaryTap: () => _actions(message),
                child: MessageBubble(message: profile.display(message)),
              ),
            if (!profile.locked && profile.isProtected(message))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Align(
                  alignment:
                      message.direction == MessageDirection.outgoing
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                  child: Text(
                    uiText('Расшифровано в Dark Message'),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _composer(int lines) {
    final locked = chat.protected && profile.locked;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child:
            _recording && !chat.protected
                ? VoiceRecorderPanel(
                  protected: false,
                  gesture: _voice,
                  createRecorder: widget.createRecorder,
                  onDone: (clip) {
                    if (!mounted || !_recording) {
                      clip?.bytes.fillRange(0, clip.bytes.length, 0);
                      return;
                    }
                    setState(() => _recording = false);
                    if (clip != null) {
                      _sendAttachment(
                        DemoAttachment.voice(clip.bytes, clip.durationMs!),
                      );
                    }
                  },
                )
                : Row(
                  children: [
                    if (!chat.protected)
                      IconButton(
                        key: const Key('demoAttach'),
                        tooltip: uiText('Прикрепить'),
                        icon: const Icon(Icons.attach_file_rounded),
                        onPressed: _busy ? null : _attach,
                      ),
                    Expanded(
                      child: DraftEditing(
                        protected: chat.protected,
                        builder:
                            (onTap) => TextField(
                              onTap: onTap,
                              key: const Key('demoComposer'),
                              controller: _draft,
                              focusNode: _focus,
                              enabled: !locked,
                              readOnly: _sending,
                              obscureText: locked,
                              maxLines:
                                  locked
                                      ? 1
                                      : widget.sendOnEnter
                                      ? lines
                                      : lines.clamp(2, 4),
                              enableIMEPersonalizedLearning: false,
                              enableSuggestions: false,
                              contextMenuBuilder:
                                  chat.protected
                                      ? privateDraftToolbar
                                      : draftToolbar,
                              autocorrect: false,
                              textInputAction:
                                  widget.sendOnEnter
                                      ? TextInputAction.send
                                      : TextInputAction.newline,
                              onEditingComplete:
                                  widget.sendOnEnter
                                      ? _draft.clearComposing
                                      : null,
                              onSubmitted:
                                  widget.sendOnEnter ? (_) => _send() : null,
                              decoration: InputDecoration(
                                hintText:
                                    locked
                                        ? uiText('Отправка заблокирована')
                                        : chat.protected
                                        ? uiText('Зашифрованное сообщение')
                                        : uiText('Сообщение'),
                                hintMaxLines: 1,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                              ),
                            ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    ValueListenableBuilder(
                      valueListenable: _draft,
                      builder:
                          (context, value, _) =>
                              !chat.protected && value.text.trim().isEmpty
                                  ? IconButton.filled(
                                    key: const Key('demoMic'),
                                    tooltip: uiText('Голосовое сообщение'),
                                    icon: const Icon(Icons.mic_none_rounded),
                                    onPressed: _busy ? null : _record,
                                  )
                                  : IconButton.filled(
                                    key: const Key('demoSend'),
                                    onPressed:
                                        locked ||
                                                _sending ||
                                                value.text.trim().isEmpty
                                            ? null
                                            : _send,
                                    tooltip:
                                        chat.protected
                                            ? uiText('Зашифровать и отправить')
                                            : uiText('Отправить'),
                                    icon: Icon(
                                      chat.protected ? Icons.lock : Icons.send,
                                    ),
                                  ),
                    ),
                  ],
                ),
      ),
    );
  }

  Widget _banner(bool compact) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    uiText('Учебный профиль'),
                    style: theme.textTheme.titleSmall,
                    maxLines: compact ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (!compact)
                    Text(
                      uiText(
                        'Сообщения остаются здесь и не отправляются в MAX.',
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            if (_query == null)
              Flexible(
                child: TextButton.icon(
                  key: const Key('demoProtection'),
                  onPressed: _busy ? null : _protection,
                  icon: Icon(chat.protected ? Icons.lock : Icons.lock_open),
                  label: const Text(
                    'Dark Message',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BoxConstraints limits) {
    final height = limits.maxHeight;
    final lineHeight = MediaQuery.textScalerOf(context).scale(24);
    final lines = ((height - 180) / lineHeight).floor().clamp(1, 4);
    final showReply = _query == null && _reply != null && height > 156;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder:
                (context, space) => Column(
                  children: [
                    if (space.maxHeight > 104)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: space.maxHeight * .65,
                        ),
                        child: SingleChildScrollView(
                          primary: false,
                          child: _banner(
                            space.maxHeight < 100 + lineHeight * 4,
                          ),
                        ),
                      ),
                    Expanded(
                      child: Material(
                        type: MaterialType.transparency,
                        child: _messages(),
                      ),
                    ),
                  ],
                ),
          ),
        ),
        if (showReply)
          Material(
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.reply),
                  ),
                  Expanded(
                    child: Text(
                      _reply!.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: uiText('Отмена'),
                    onPressed: () => setState(() => _reply = null),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
        if (_query == null)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: height - (showReply ? 48 : 0),
            ),
            child: _composer(lines),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ScaffoldMessenger(
      key: _messenger,
      child: ListenableBuilder(
        listenable: profile,
        builder:
            (context, _) => Scaffold(
              key: const Key('demoChatScreen'),
              backgroundColor:
                  colors.brightness == Brightness.dark
                      ? const Color(0xff111419)
                      : const Color(0xffdeedfa),
              appBar: AppBar(
                leadingWidth: 44,
                titleSpacing: 4,
                title:
                    _query == null
                        ? Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                        : TextField(
                          autofocus: true,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(
                            hintText: uiText('Поиск в чате'),
                          ),
                          onChanged: (value) => setState(() => _query = value),
                        ),
                actions: [
                  if (!chat.protected)
                    IconButton(
                      tooltip:
                          _query == null
                              ? uiText('Поиск в чате')
                              : uiText('Закрыть'),
                      icon: Icon(_query == null ? Icons.search : Icons.close),
                      onPressed:
                          _busy
                              ? null
                              : () => setState(
                                () => _query = _query == null ? '' : null,
                              ),
                    ),
                  if (chat.protected || chat.messages.any(profile.isProtected))
                    IconButton(
                      key: const Key('demoLock'),
                      tooltip:
                          profile.locked
                              ? uiText('Показать зашифрованные сообщения')
                              : uiText('Скрыть зашифрованные сообщения'),
                      icon: Icon(
                        profile.locked
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed:
                          _busy
                              ? null
                              : () => profile.setLocked(!profile.locked),
                    ),
                ],
              ),
              body: SafeArea(
                top: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: LayoutBuilder(builder: _body),
                  ),
                ),
              ),
            ),
      ),
    );
  }
}
