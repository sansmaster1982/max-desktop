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

// Selection never reveals content. Delivery checks both chats separately.
bool _canSelect(MaxMessage m, DarkChat dark) =>
    dark.writable &&
    _confirmed(m) &&
    m.text != protectedForwardLabel &&
    (m.attaches.isNotEmpty || m.text.trim().isNotEmpty);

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
      title: Text(
        DesktopPane.maybeOf(context) != null ||
                Theme.of(context).platform == TargetPlatform.windows
            ? uiText("Выбрано {0}", [marked.length])
            : '${marked.length}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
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
    final desktop =
        DesktopPane.maybeOf(context) != null ||
        Theme.of(context).platform == TargetPlatform.windows;
    final reply = !desktop && ordinary && marked.length == 1;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            if (reply)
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
            if (!reply)
              Expanded(
                child: TextButton.icon(
                  onPressed:
                      _forwardingSelection
                          ? null
                          : () => _sendSelection(
                            marked,
                            dark,
                            revision,
                            here: true,
                          ),
                  icon: const Icon(Icons.send_outlined),
                  label: Text(uiText("В этот чат")),
                ),
              ),
            Expanded(
              child: TextButton.icon(
                onPressed:
                    _forwardingSelection
                        ? null
                        : () =>
                            _sendSelection(marked, dark, revision, here: false),
                icon: const Icon(Icons.forward_rounded),
                label: Text(uiText("Переслать")),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendSelection(
    List<MaxMessage> marked,
    DarkChat source,
    Object revision, {
    required bool here,
  }) async {
    if (_forwardingSelection ||
        !_active(source, revision) ||
        marked.isEmpty ||
        marked.any(
          (m) => m.chatId != widget.chatId || !_canSelect(m, source),
        )) {
      return;
    }
    final items = List<MaxMessage>.unmodifiable(marked);
    final single = items.length == 1 ? items.single : null;
    // Keep the existing single attachment actions and their save/share prompts.
    if (single != null &&
        _canSendFiles(single, source) &&
        !isDarkText(single.text) &&
        source.enabled != isDarkMessage(single)) {
      _mark(null, revision);
      if (here) {
        await _sendHere(_mediaOf(items), revision);
      } else {
        _pickFileTarget(_mediaOf(items), revision);
      }
      return;
    }
    final fileCount = items.fold<int>(0, (n, m) => n + m.attaches.length);
    Future<bool> deliver(
      BuildContext ctx,
      WidgetRef scope,
      MaxChat target,
      String title,
    ) => _deliverSelection(
      ctx,
      scope,
      items,
      source,
      revision,
      target.id,
      title,
      fileCount,
    );
    if (!here) {
      _mark(null, revision);
      await Navigator.of(context).push<MaxChat>(
        MaterialPageRoute(
          builder:
              (_) => ForwardPickerScreen.multiple(
                messageIds: items.map((m) => m.id!).toList(),
                attachmentCount: fileCount,
                sourceChatId: widget.chatId,
                sourceRevision: revision,
                share: deliver,
              ),
        ),
      );
      return;
    }
    final chat =
        ref
            .read(chatsListProvider)
            .valueOrNull
            ?.where((c) => c.id == widget.chatId)
            .firstOrNull;
    if (chat == null || chat.isHidden) return;
    _setForwarding(true);
    try {
      final done = await deliver(
        context,
        ref,
        chat,
        chat.isSaved
            ? uiText("Избранное")
            : chat.title ?? widget.title ?? uiText("Чат {0}", [chat.id]),
      );
      if (done && _active(source, revision)) {
        _mark(null, revision);
        _scrollToEnd();
      }
    } finally {
      _setForwarding(false);
    }
  }

  Future<bool> _deliverSelection(
    BuildContext ctx,
    WidgetRef scope,
    List<MaxMessage> items,
    DarkChat source,
    Object revision,
    int destination,
    String title,
    int fileCount,
  ) async {
    final route = ModalRoute.of(ctx);
    final messenger = ScaffoldMessenger.of(ctx);
    final target = scope.read(darkChatProvider(destination));
    await target.ready;
    final targetRevision = target.revision;
    final protected = target.enabled;
    bool current() =>
        ctx.mounted &&
        route?.isCurrent == true &&
        _active(source, revision) &&
        (destination != widget.chatId || identical(_markRevision, revision)) &&
        target.current(targetRevision) &&
        target.writable &&
        target.enabled == protected &&
        identical(scope.read(darkChatProvider(destination)), target) &&
        identical(scope.read(darkChatProvider(widget.chatId)), source);
    void notify(String message) {
      if (ctx.mounted && messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    }

    if (!ctx.mounted || !current()) {
      notify(uiText("Отправка заблокирована. Проверьте Dark Message."));
      return false;
    }
    final hasProtected = items.any(isDarkMessage);
    if (hasProtected && protected && !source.unlocked) {
      notify(
        uiText("Откройте Dark Message в исходном чате и повторите пересылку."),
      );
      return false;
    }
    if (items.any(
      (m) => m.attaches.any((a) => isEncryptedMedia(a) && !isDarkFile(a)),
    )) {
      notify(uiText("Пересылка этого сообщения недоступна."));
      return false;
    }
    final confirmed = await showDialog<bool>(
      context: ctx,
      builder:
          (dialog) => AlertDialog(
            scrollable: true,
            title: Text(
              items.length == 1
                  ? uiText("Переслать сообщение?")
                  : uiText("Переслать выбранные сообщения ({0})?", [
                    items.length,
                  ]),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(dialog).textTheme.titleMedium),
                if (fileCount > 1)
                  Text(
                    uiText(
                      "Вместе с сообщениями будут пересланы все вложения ({0}).",
                      [fileCount],
                    ),
                  ),
                if (protected || source.enabled || hasProtected) ...[
                  const SizedBox(height: 10),
                  Text(
                    protected
                        ? uiText("Шифрование включено")
                        : uiText("Без шифрования"),
                    style: TextStyle(
                      color:
                          protected ? null : Theme.of(dialog).colorScheme.error,
                    ),
                  ),
                  if (!protected && hasProtected)
                    Text(
                      uiText(
                        "Защищённые сообщения и файлы останутся зашифрованными. Для открытия нужен исходный пароль.",
                      ),
                    ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(uiText("Переслать")),
              ),
            ],
          ),
    );
    if (confirmed != true || !current()) return false;
    var delivered = 0;
    var attempted = false;
    void check() {
      if (!current()) {
        throw DarkChatError(
          uiText("Настройки чата изменились. Пересылка отменена."),
        );
      }
    }

    try {
      final repo = await scope.read(messagesRepositoryProvider.future);
      for (final item in items) {
        check();
        if (!protected && !source.enabled && !isDarkMessage(item)) {
          attempted = true;
          await repo.forwardMessage(
            sourceChatId: widget.chatId,
            messageId: item.id!,
            targetChatId: destination,
            current: current,
          );
        } else {
          // Only unwrap a packet for another protected send. An ordinary
          // destination always gets the original ciphertext, never its preview.
          var text = item.text;
          if (protected && isDarkText(text)) {
            final plain = await source.reveal(text, revision, current);
            check();
            if (plain == null) {
              throw DarkChatError(
                uiText("Не удалось расшифровать. Проверьте пароль."),
              );
            }
            text = plain;
          }
          Future<void> send(String caption, List<UploadInput> inputs) async {
            check();
            await target.dispatch(
              revision: targetRevision,
              text: caption,
              inputs: inputs,
              relaySource:
                  protected ? (chat: source, revision: revision) : null,
              deliver: (body, files) async {
                check();
                attempted = true;
                final message =
                    files.isEmpty
                        ? await repo.sendText(
                          destination,
                          body,
                          darkBinding: target.deliveryBinding,
                        )
                        : await repo.sendMedia(
                          destination,
                          files,
                          text: body,
                          darkBinding: target.deliveryBinding,
                        );
                if (!_confirmed(message)) throw const FormatException();
              },
            );
          }

          if (item.attaches.isEmpty) {
            await send(text, const []);
          } else {
            await withForwardInputs(
              scope,
              MessageMedia(item.chatId, item.id, item.attaches),
              current,
              (inputs) async {
                if (protected && text.isNotEmpty) {
                  await send(text, const []);
                  await send('', inputs);
                } else {
                  await send(text, inputs);
                }
              },
              protected: protected,
            );
          }
        }
        delivered++;
      }
      notify(uiText("Переслано в «{0}»", [title]));
      return true;
    } catch (error) {
      if (attempted) {
        notify(
          uiText(
            "Пересылка остановлена. Подтверждено {0} из {1}. Проверьте чат перед повтором.",
            [delivered, items.length],
          ),
        );
        // Close the picker after a possibly accepted write to avoid replaying it.
        return true;
      }
      notify(
        error is DarkChatError
            ? error.message
            : uiText("Не удалось отправить сообщение."),
      );
      return false;
    }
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
