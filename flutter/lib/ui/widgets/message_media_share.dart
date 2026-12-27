part of 'media_player.dart';

/// A single explicit action for one viewer or a group of selected messages.
/// Text, download URLs, credentials and any player-private copies stay in MAXIM.
Future<bool> shareMessageFiles(
  BuildContext context,
  WidgetRef ref,
  List<MessageMedia> messages, {
  required bool Function() current,
  File? viewerSource,
}) async {
  if (!OutgoingFiles.supported || !current() || !context.mounted) return false;
  final client = ref.read(maxClientProvider);
  final owner = client.myProfileId;
  if (owner == null || owner <= 0) return false;
  final count = messages.fold<int>(0, (n, m) => n + m.items.length);
  if (count == 0 || messages.any((m) => m.items.isEmpty)) return false;
  final messenger = ScaffoldMessenger.of(context);
  if (count > OutgoingFiles.maxCount) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          uiText("Выберите не больше {0} файлов.", [OutgoingFiles.maxCount]),
        ),
      ),
    );
    return false;
  }
  final route = ModalRoute.of(context);
  if (route?.isCurrent != true) return false;
  final navigator = Navigator.of(context);
  var cancelled = false;
  final progress = ValueNotifier<int>(0);
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder:
        (ctx) => AlertDialog(
          scrollable: true,
          title: Text(uiText("Подготовка файлов")),
          content: ValueListenableBuilder<int>(
            valueListenable: progress,
            builder:
                (_, n, __) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(value: n == 0 ? null : n / count),
                    if (count > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text('$n / $count'),
                      ),
                  ],
                ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                Navigator.pop(ctx);
              },
              child: Text(uiText("Отменить")),
            ),
          ],
        ),
  );
  unawaited(navigator.push(dialog));
  bool valid() =>
      !cancelled &&
      context.mounted &&
      current() &&
      client.myProfileId == owner &&
      identical(ref.read(maxClientProvider), client);
  bool preparing() => valid() && dialog.isCurrent;
  OutgoingFiles? staged;
  try {
    final batch = await OutgoingFiles.create();
    staged = batch;
    for (final message in messages) {
      for (final item in message.items) {
        if (!preparing()) return false;
        final ok = await message._withSource(
          ref,
          item,
          valid: preparing,
          forShare: true,
          source: count == 1 && !isEncryptedMedia(item) ? viewerSource : null,
          consume: (file, name, mime) async {
            await batch.add(
              file,
              name: name,
              mimeType: mime,
              encrypted: isEncryptedMedia(item),
              current: preparing,
            );
            return true;
          },
        );
        if (!preparing()) return false;
        if (!ok) throw const FileSystemException();
        progress.value++;
      }
    }
    if (!preparing()) return false;
    navigator.removeRoute(dialog);
    if (!await batch.present(() => valid() && route!.isCurrent)) {
      throw const FileSystemException();
    }
    return true;
  } catch (_) {
    if (preparing() ||
        (valid() &&
            route?.isCurrent == true &&
            !dialog.isActive &&
            progress.value == count)) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            uiText(
              "Не удалось поделиться файлами. Проверьте подключение и свободное место.",
            ),
          ),
        ),
      );
    }
    return false;
  } finally {
    if (dialog.isActive) navigator.removeRoute(dialog);
    unawaited(dialog.completed.whenComplete(progress.dispose));
    await staged?.dispose();
  }
}

/// Send a fresh attachment, without a caption, quote or source-chat metadata.
/// Only the destination's dispatcher decides whether to encrypt the new upload.
Future<bool> sendAttachmentCopies(
  BuildContext context,
  WidgetRef ref,
  List<MessageMedia> messages,
  int targetId,
  String title,
  bool Function() active,
) async {
  if (!context.mounted || !active()) return false;
  final messenger = ScaffoldMessenger.of(context);
  final client = ref.read(maxClientProvider);
  final owner = client.myProfileId;
  if (owner == null || owner <= 0) return false;
  bool visible() =>
      context.mounted &&
      active() &&
      ModalRoute.isCurrentOf(context) == true &&
      client.myProfileId == owner &&
      identical(ref.read(maxClientProvider), client);
  bool fail(String message) {
    if (visible()) messenger.showSnackBar(SnackBar(content: Text(message)));
    return false;
  }

  final items = messages.expand((m) => m.items);
  final count = items.length;
  if (!visible() || count == 0 || messages.any((m) => m.items.isEmpty)) {
    return false;
  }
  if (count > 10) {
    return fail(uiText("Выберите не больше {0} файлов.", [10]));
  }
  try {
    if (items.any(isEncryptedMedia)) {
      if (!items.every(
        (a) => a.type == MaxAttachType.file && _darkName(a.fileName),
      )) {
        return fail(uiText("Пересылка недоступна для защищённых чатов."));
      }
      return await forwardEncryptedFiles(
        context,
        ref,
        messages,
        targetId,
        title,
        active,
      );
    }
    final target = ref.read(darkChatProvider(targetId));
    await target.ready;
    final revision = target.revision;
    final protected = target.enabled;
    bool current() =>
        visible() &&
        target.current(revision) &&
        target.enabled == protected &&
        target.writable &&
        !target.busy;
    if (!context.mounted) return false;
    if (!current()) {
      return fail(uiText("Отправка заблокирована. Проверьте Dark Message."));
    }
    final here = messages.every((m) => m.chatId == targetId);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(
              here
                  ? uiText("Отправить в этот чат")
                  : uiText("Переслать в другой чат"),
            ),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(uiText("Файлов без подписи: {0}", [count])),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      protected ? Icons.lock_outline : Icons.lock_open,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        protected
                            ? uiText("Шифрование включено")
                            : uiText("Без шифрования"),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color:
                              protected
                                  ? null
                                  : Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(uiText("Отправить")),
              ),
            ],
          ),
    );
    if (confirmed != true) return false;
    await _withForwardBatch(
      ref,
      messages,
      current,
      (inputs) => ref
          .read(chatHistoryProvider(targetId).notifier)
          .sendMedia(inputs, revision: revision),
      protected: protected,
    );
    return true;
  } on DarkChatError catch (e) {
    return fail(e.message);
  } catch (_) {
    return fail(uiText("Не удалось отправить сообщение."));
  }
}

/// Keep upload snapshots alive until the caller finishes dispatch. The
/// destination still applies its own encryption and payload limits.
Future<void> withForwardInputs(
  WidgetRef ref,
  MessageMedia message,
  bool Function() current,
  Future<void> Function(List<UploadInput>) deliver, {
  bool protected = false,
}) => _withForwardBatch(ref, [message], current, deliver, protected: protected);

Future<void> _withForwardBatch(
  WidgetRef ref,
  List<MessageMedia> messages,
  bool Function() active,
  Future<void> Function(List<UploadInput>) deliver, {
  required bool protected,
}) async {
  if (!active()) {
    throw DarkChatError(
      uiText("Настройки чата изменились. Пересылка отменена."),
    );
  }
  final client = ref.read(maxClientProvider);
  final owner = client.myProfileId;
  bool current() =>
      active() &&
      owner != null &&
      owner > 0 &&
      client.myProfileId == owner &&
      identical(ref.read(maxClientProvider), client);
  final count = messages.fold<int>(0, (n, m) => n + m.items.length);
  if (count == 0 || messages.any((m) => m.items.isEmpty)) {
    throw const FormatException();
  }
  if (count > 10) {
    throw DarkChatError(uiText("Выберите не больше {0} файлов.", [10]));
  }
  final inputs = <UploadInput>[];
  Directory? cache;
  try {
    void check() {
      if (!current()) {
        throw DarkChatError(
          uiText("Настройки чата изменились. Пересылка отменена."),
        );
      }
    }

    check();
    var remaining = 1024 * 1024 * 1024;
    for (final message in messages) {
      for (final item in message.items) {
        check();
        final ready = await message._withSource(
          ref,
          item,
          valid: current,
          forShare: true,
          consume: (file, name, mime) async {
            // _withSource removes its own temporary A/V downloads on return.
            // Use a separate snapshot for the upload and any outbox retry.
            final path = await file.resolveSymbolicLinks();
            final encrypted = isEncryptedMedia(item);
            if (_darkName(name) != encrypted ||
                _darkName(file.path) != encrypted ||
                _darkName(path) != encrypted ||
                p.split(path).any((v) => v.startsWith('maxim-private-')) ||
                await FileSystemEntity.isLink(file.path)) {
              throw const FormatException();
            }
            final source = File(path);
            final stat = await source.stat();
            if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
              throw const FileSystemException();
            }
            if (stat.size > remaining ||
                encrypted && stat.size > DarkMessage.maxPayloadBytes ||
                !encrypted &&
                    protected &&
                    stat.size > DarkMessage.maxFileBytes ||
                utf8.encode(name).length > 240) {
              throw DarkChatError(uiText("Слишком большой файл."));
            }
            check();
            if (encrypted) {
              // Keep the original envelope. Never forward the player's plaintext.
              inputs.add(
                UploadInput(
                  path: file.path,
                  fileName: name,
                  type: MaxAttachType.file,
                  mimeType: 'application/octet-stream',
                ),
              );
              remaining -= stat.size;
              return true;
            }
            final root = cache ??= await getTemporaryDirectory();
            check();
            final folder = Directory(
              p.join(root.path, 'maxim-resend-${const Uuid().v4()}'),
            );
            await folder.create();
            final copy = File(p.join(folder.path, name));
            try {
              await copy.create(exclusive: true);
            } catch (_) {
              await folder.delete();
              rethrow;
            }
            inputs.add(
              ResentFileInput(
                path: copy.path,
                type: item.type,
                fileName: name,
                mimeType: mime,
                width: item.width,
                height: item.height,
                durationMs: item.durationMs,
              ),
            );
            final sink = copy.openWrite();
            try {
              var length = 0;
              await sink.addStream(
                source.openRead().map((chunk) {
                  check();
                  length += chunk.length;
                  if (length > stat.size) throw const FileSystemException();
                  return chunk;
                }),
              );
              if (length != stat.size) throw const FileSystemException();
              await sink.flush();
            } finally {
              await sink.close();
            }
            final after = await source.stat();
            if (after.modified != stat.modified || after.size != stat.size) {
              throw const FileSystemException();
            }
            remaining -= stat.size;
            return true;
          },
        );
        check();
        if (!ready) throw const FileSystemException();
      }
    }
    check();
    if (inputs.length != count) throw const FileSystemException();
    await deliver(List.unmodifiable(inputs));
  } finally {
    final root = cache;
    if (root != null) {
      for (final copy in inputs.whereType<ResentFileInput>().where(
        (c) => !c.retained,
      )) {
        try {
          await ResentFileInput.remove(File(copy.path), root);
        } on FileSystemException {
          // Eviction can race cleanup. Never delete a replaced directory.
        }
      }
    }
  }
}

/// Forward protected *files* as files. A server FORWARD would also expose source
/// chat metadata or include a caption. Never read the player's revealed bytes.
Future<bool> forwardEncryptedFiles(
  BuildContext context,
  WidgetRef ref,
  List<MessageMedia> messages,
  int targetId,
  String title,
  bool Function() active,
) async {
  final client = ref.read(maxClientProvider);
  final owner = client.myProfileId;
  final target = ref.read(darkChatProvider(targetId));
  await target.ready;
  final revision = target.revision;
  bool current() =>
      context.mounted &&
      active() &&
      ModalRoute.isCurrentOf(context) == true &&
      owner != null &&
      owner > 0 &&
      client.myProfileId == owner &&
      identical(ref.read(maxClientProvider), client) &&
      target.writable &&
      target.current(revision);
  if (!context.mounted) return false;
  if (!current()) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(uiText("Пересылка недоступна для защищённых чатов.")),
      ),
    );
    return false;
  }
  final count = messages.fold<int>(0, (n, m) => n + m.items.length);
  if (count == 0 || count > 10) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(uiText("Выберите не больше {0} файлов.", [10]))),
    );
    return false;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(
            uiText(
              "Переслать только файлы .darkm ({0})? Для открытия потребуется исходный пароль.",
              [count],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(uiText("Отмена")),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(uiText("Переслать")),
            ),
          ],
        ),
  );
  if (confirmed != true || !current()) return false;
  if (messages
      .expand((m) => m.items)
      .any(
        (item) => item.type != MaxAttachType.file || !_darkName(item.fileName),
      )) {
    throw const FormatException();
  }
  await _withForwardBatch(
    ref,
    messages,
    current,
    (inputs) => ref
        .read(chatHistoryProvider(targetId).notifier)
        .sendMedia(inputs, revision: revision),
    protected: target.enabled,
  );
  return true;
}
