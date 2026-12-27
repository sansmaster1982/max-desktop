part of 'chat_screen.dart';

bool _confirmed(MaxMessage m) =>
    m.id != null &&
    m.id != 0 &&
    const {
      MessageStatus.sent,
      MessageStatus.read,
      MessageStatus.delivered,
    }.contains(m.status);

bool _canSendFiles(MaxMessage m, DarkChat dark) =>
    dark.writable &&
    _confirmed(m) &&
    m.attaches.isNotEmpty &&
    m.text != protectedForwardLabel &&
    (m.attaches.every(isDarkFile) ||
        !isDarkMessage(m) && !m.attaches.any(isEncryptedMedia));

bool _canSelect(MaxMessage m, DarkChat dark) =>
    m.attaches.isNotEmpty
        ? _canSendFiles(m, dark)
        : dark.writable &&
            !dark.enabled &&
            _confirmed(m) &&
            m.text.trim().isNotEmpty &&
            m.text != protectedForwardLabel &&
            !isDarkText(m.text);

String _quote(MaxMessage m) {
  if (m.text.trim().isNotEmpty) return m.text;
  final file = m.attaches.firstOrNull;
  return file?.fileName?.trim().isNotEmpty == true
      ? file!.fileName!
      : chatPreview(m.text, m.attaches);
}

extension _FileSelection on ChatScreenState {
  List<MessageMedia> _mediaOf(List<MaxMessage> marked) => [
    for (final m in marked) MessageMedia(m.chatId, m.id, m.attaches),
  ];

  bool _active(DarkChat dark, Object revision) =>
      mounted &&
      dark.current(revision) &&
      dark.writable &&
      ref.read(maxClientProvider).myProfileId == _ownerId;

  AppBar _selectionBar(
    List<MaxMessage> marked,
    DarkChat dark,
    Object revision,
  ) {
    final single = marked.length == 1 ? marked.single : null;
    final files = _mediaOf(marked);
    final ordinary = marked.every((m) => !isDarkMessage(m));
    final copyText =
        !dark.enabled &&
        ordinary &&
        marked.any((m) => m.text.trim().isNotEmpty);
    return AppBar(
      leading: IconButton(
        tooltip: uiText("Отмена"),
        icon: const Icon(Icons.close),
        onPressed: () => _mark(null, revision),
      ),
      titleSpacing: 0,
      title: Text('${marked.length}'),
      actions: [
        if (copyText)
          IconButton(
            icon: const Icon(Icons.copy),
            tooltip: uiText("Копировать"),
            onPressed: () async {
              if (!_active(dark, revision) || dark.enabled) return;
              // The history is chronological regardless of the order of taps.
              final text = marked
                  .map((m) => m.text)
                  .where((line) => line.trim().isNotEmpty)
                  .join('\n');
              final copied = await _copyToClipboard(text);
              if (copied && _active(dark, revision)) _mark(null, revision);
            },
          ),
        if (single != null && files.single.available.isNotEmpty)
          IconButton(
            icon: const Icon(Icons.save_alt),
            tooltip: uiText("Сохранить копию"),
            onPressed: () async {
              await files.single.choose(
                context,
                ref,
                () => _active(dark, revision),
              );
              if (_active(dark, revision)) _mark(null, revision);
            },
          ),
        if (OutgoingFiles.supported &&
            marked.every((m) => m.attaches.isNotEmpty) &&
            (ordinary || marked.every((m) => m.attaches.every(isDarkFile))))
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: uiText("Поделиться"),
            onPressed: () async {
              final result = await shareMessageFiles(
                context,
                ref,
                files,
                current: () => _active(dark, revision),
              );
              if (result && _active(dark, revision)) _mark(null, revision);
            },
          ),
        if (single != null)
          IconButton(
            icon: const Icon(Icons.more_vert),
            tooltip: uiText("Другие действия"),
            onPressed: () {
              _mark(null, revision);
              _onMessageLongPress(single, more: true);
            },
          ),
      ],
    );
  }

  Widget _selectionFooter(
    List<MaxMessage> marked,
    DarkChat dark,
    Object revision,
  ) {
    final ordinary = !dark.enabled && marked.every((m) => !isDarkMessage(m));
    final canCopyFiles =
        marked.every((m) => _canSendFiles(m, dark)) &&
        (marked.every((m) => m.attaches.every(isDarkFile)) ||
            marked.every((m) => !isDarkMessage(m)));
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            if (ordinary && marked.length == 1)
              Expanded(
                child: TextButton.icon(
                  onPressed: () {
                    if (!_active(dark, revision)) return;
                    _replyTo = marked.single;
                    _replyRevision = revision;
                    _mark(null, revision);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (_active(dark, revision) &&
                          _composer.canRequestFocus) {
                        _composer.requestFocus();
                      }
                    });
                  },
                  icon: const Icon(Icons.reply_rounded),
                  label: Text(uiText("Ответить")),
                ),
              ),
            if (!ordinary && canCopyFiles)
              Expanded(
                child: TextButton.icon(
                  onPressed: () {
                    _mark(null, revision);
                    _sendHere(_mediaOf(marked), revision);
                  },
                  icon: const Icon(Icons.send_outlined),
                  label: Text(uiText("В этот чат")),
                ),
              ),
            if (ordinary || canCopyFiles)
              Expanded(
                child: TextButton.icon(
                  onPressed: () {
                    _mark(null, revision);
                    _forwardFiles(marked, revision);
                  },
                  icon: const Icon(Icons.forward_rounded),
                  label: Text(uiText("Переслать")),
                ),
              )
            else
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    uiText("Пересылка недоступна для защищённых чатов."),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pinnedBar(
    int pin,
    List<MaxMessage> messages,
    DarkChat dark,
    Object revision,
  ) {
    final line =
        messages.where((m) => m.id == pin && !isDarkMessage(m)).firstOrNull;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () async {
                if (!_active(dark, revision)) return;
                try {
                  var row = line;
                  var limit = messages.length;
                  if (row == null) {
                    final db = await ref.read(appDatabaseProvider.future);
                    if (!_active(dark, revision)) return;
                    row = await db.messageById(pin);
                    if (row == null ||
                        row.chatId != widget.chatId ||
                        isDarkMessage(row)) {
                      throw const FormatException();
                    }
                    final count = await db.raw.rawQuery(
                      'SELECT COUNT(*) AS depth FROM messages WHERE chat_id = ? AND time_ms >= ?',
                      [widget.chatId, row.timeMs],
                    );
                    limit = count.single['depth'] as int;
                  }
                  if (_active(dark, revision)) {
                    await _jumpTo((
                      row: chatRowKey(row),
                      depth: limit,
                      revision: revision,
                    ));
                  }
                } catch (_) {
                  if (mounted && _active(dark, revision)) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(uiText("Сообщение больше недоступно")),
                      ),
                    );
                  }
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.push_pin_outlined, size: 18),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        line == null
                            ? uiText("Закреплённое сообщение")
                            : _quote(line),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            tooltip: uiText("Открепить"),
            onPressed:
                () => ref
                    .read(messagePinProvider(widget.chatId).notifier)
                    .set(null),
          ),
        ],
      ),
    );
  }

  void _pickFileTarget(List<MessageMedia> files, Object revision) {
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (!_active(dark, revision)) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder:
            (_) => ForwardPickerScreen.share(
              sourceChatId: widget.chatId,
              onShare:
                  (ctx, scope, chat, title) => sendAttachmentCopies(
                    ctx,
                    scope,
                    files,
                    chat.id,
                    title,
                    () => _active(dark, revision),
                  ),
            ),
      ),
    );
  }

  void _forwardFiles(List<MaxMessage> messages, Object revision) {
    final dark = ref.read(darkChatProvider(widget.chatId));
    if (messages.isEmpty ||
        !_active(dark, revision) ||
        messages.any((m) => m.chatId != widget.chatId)) {
      return;
    }
    if (messages.any((m) => !_confirmed(m))) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uiText("Сначала дождитесь подтверждения отправки сообщения."),
          ),
        ),
      );
      return;
    }
    final protected = messages.every(
      (m) => m.attaches.isNotEmpty && m.attaches.every(isDarkFile),
    );
    if (protected || dark.enabled) {
      if (messages.every((m) => _canSendFiles(m, dark))) {
        _pickFileTarget(_mediaOf(messages), revision);
      }
      return;
    }
    if (messages.any(
      (m) =>
          isDarkMessage(m) ||
          m.text == protectedForwardLabel ||
          m.attaches.any(isEncryptedMedia),
    )) {
      return;
    }
    final ids = messages.map((m) => m.id!).toSet().toList();
    final attachments = messages.fold<int>(
      0,
      (sum, m) => sum + m.attaches.length,
    );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder:
            (_) =>
                ids.length == 1
                    ? ForwardPickerScreen(
                      messageId: ids.single,
                      attachmentCount: attachments,
                      sourceChatId: widget.chatId,
                      sourceRevision: revision,
                    )
                    : ForwardPickerScreen.multiple(
                      messageIds: ids,
                      attachmentCount: attachments,
                      sourceChatId: widget.chatId,
                      sourceRevision: revision,
                    ),
      ),
    );
  }
}
