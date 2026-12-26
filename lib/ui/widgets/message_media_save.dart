part of 'media_player.dart';

/// Ordinary files only. Decrypted copies always have their own confirmation.
class MessageMedia {
  const MessageMedia(this.chatId, this.messageId, this.items);
  final int chatId;
  final int? messageId;
  final List<MaxAttach> items;

  static String kind(MaxAttach a) {
    if (isEncryptedMedia(a)) return '';
    if (a.type == MaxAttachType.file) {
      final mime = lookupMimeType(a.fileName ?? '') ?? a.mimeType ?? '';
      if (const {
        'image/jpeg',
        'image/png',
        'image/webp',
        'image/gif',
        'image/avif',
        'image/heic',
        'image/heif',
      }.contains(mime)) {
        return 'image';
      }
      if (const {
        'video/mp4',
        'video/webm',
        'video/quicktime',
        'video/3gpp',
        'video/x-matroska',
      }.contains(mime)) {
        return 'video';
      }
      if (const {
        'audio/aac',
        'audio/mpeg',
        'audio/mp4',
        'audio/ogg',
        'audio/flac',
        'audio/wav',
        'audio/x-wav',
      }.contains(mime)) {
        return 'audio';
      }
      return 'document';
    }
    return switch (a.type) {
      MaxAttachType.photo || MaxAttachType.sticker => 'image',
      MaxAttachType.video || MaxAttachType.videoMsg => 'video',
      _ => 'audio',
    };
  }

  static bool _gallery(MaxAttach a) =>
      const {'video', 'image'}.contains(kind(a));
  List<MaxAttach> get available =>
      items
          .where(
            (a) =>
                !isEncryptedMedia(a) && a.status != MaxAttachStatus.downloading,
          )
          .toList();

  Future<void> choose(
    BuildContext context,
    WidgetRef ref,
    bool Function() current,
  ) async {
    final choices = available;
    if (choices.isEmpty || !current()) return;
    var selected = choices.first;
    if (choices.length > 1) {
      final picked = await showModalBottomSheet<MaxAttach>(
        context: context,
        useSafeArea: true,
        builder:
            (ctx) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, item) in choices.indexed)
                    ListTile(
                      leading: Icon(
                        _gallery(item)
                            ? Icons.perm_media_outlined
                            : Icons.file_present,
                      ),
                      title: Text(
                        item.fileName ?? '${uiText("Файл")} ${i + 1}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(ctx, item),
                    ),
                ],
              ),
            ),
      );
      if (picked == null || !context.mounted || !current()) return;
      selected = picked;
    }
    if (context.mounted) await save(context, ref, selected, current: current);
  }

  Future<void> save(
    BuildContext context,
    WidgetRef ref,
    MaxAttach selected, {
    required bool Function() current,
    File? source,
  }) async {
    if (!current() || isEncryptedMedia(selected) || !context.mounted) return;
    final client = ref.read(maxClientProvider);
    final owner = client.myProfileId;
    if (owner == null || owner <= 0) return;
    bool valid() => context.mounted && current() && client.myProfileId == owner;
    final album = available.where(_gallery).toList();
    var batch = [selected];
    if (defaultTargetPlatform == TargetPlatform.android &&
        _gallery(selected) &&
        album.length > 1) {
      final all = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        builder:
            (ctx) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.download_outlined),
                    title: Text(uiText("Только это")),
                    onTap: () => Navigator.pop(ctx, false),
                  ),
                  ListTile(
                    leading: const Icon(Icons.collections_outlined),
                    title: Text(uiText("Все")),
                    trailing: Text('${album.length}'),
                    onTap: () => Navigator.pop(ctx, true),
                  ),
                ],
              ),
            ),
      );
      if (all == null || !valid()) return;
      if (all) batch = album;
    }
    int done = 0;
    for (final item in batch) {
      if (!valid()) return;
      try {
        final saved = await _withSource(
          ref,
          item,
          valid: valid,
          source: identical(item, selected) ? source : null,
          consume: (file, name, mime) async {
            if (_gallery(item) &&
                await AndroidAttachmentActions.saveToGallery(
                  path: file.path,
                  name: name,
                  mimeType: mime,
                )) {
              return true;
            }
            return valid() &&
                await saveAttachment(name: name, source: file, current: valid);
          },
        );
        if (!saved) {
          if (batch.length == 1) return;
          break;
        }
        done++;
      } catch (_) {
        // An unavailable file must not prevent saving the rest of the album.
      }
    }
    if (!context.mounted || !valid()) return;
    final label =
        batch.length > 1
            ? uiText("Сохранено файлов: {0} из {1}", [done, batch.length])
            : done == 1
            ? uiText("Готово")
            : uiText("Не удалось сохранить копию.");
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(label)));
  }

  // Keep all downloads and temporary lifetimes identical for saving and sharing.
  Future<bool> _withSource(
    WidgetRef ref,
    MaxAttach item, {
    required bool Function() valid,
    required Future<bool> Function(File, String, String) consume,
    bool forShare = false,
    File? source,
  }) async {
    if (!valid() ||
        (isEncryptedMedia(item) &&
            (!forShare || item.type != MaxAttachType.file))) {
      return false;
    }
    final client = ref.read(maxClientProvider);
    final owner = client.myProfileId;
    if (owner == null || owner <= 0) return false;
    Directory? temp;
    try {
      var file = source;
      final local = item.localPath;
      if (file == null &&
          local != null &&
          local.isNotEmpty &&
          await File(local).exists()) {
        file = File(local);
      }
      if (!valid()) return false;
      if (file == null) {
        if (item.type == MaxAttachType.file) {
          final id = messageId;
          if (id == null) throw const FileSystemException();
          final result = await ref
              .read(chatHistoryProvider(chatId).notifier)
              .downloadAttach(item, id);
          if (result == null) throw const FileSystemException();
          file = File(result);
        } else if (kind(item) == 'image') {
          for (final url
              in {
                item.downloadUrl,
                if (!forShare || item.downloadUrl == null) item.thumbnailUrl,
              }.whereType<String>()) {
            if (!valid()) return false;
            if (accountImageKey(owner, url) == null) continue;
            try {
              final cached = await AccountImage.original(owner, url);
              final header = await _header(cached);
              if (lookupMimeType(
                    '',
                    headerBytes: header,
                  )?.startsWith('image/') ==
                  true) {
                file = cached;
                break;
              }
            } on Exception {
              // A stale full-size URL may still have a working preview.
            }
          }
          if (file == null) throw const FileSystemException();
        } else {
          final cache = await getTemporaryDirectory();
          if (!valid()) return false;
          final httpClient = http.Client();
          try {
            final response = await openPlaybackStream(
              item,
              httpClient: httpClient,
              current: valid,
              refresh: () async {
                final repo = await ref.read(messagesRepositoryProvider.future);
                if (!valid() || !identical(client, repo.client)) {
                  throw _unavailable;
                }
                return repo.playbackInfo(
                  item,
                  owner: owner,
                  chatId: chatId,
                  messageId: messageId,
                );
              },
            );
            file = await _MediaPlayerState._download(
              response,
              cache,
              valid,
              audio: kind(item) == 'audio',
              created: (dir) => temp = dir,
            );
          } finally {
            httpClient.close();
          }
        }
      }
      if (!valid()) return false;
      final header = await _header(file);
      if (header.isEmpty || !valid()) throw const FormatException();
      if (isEncryptedMedia(item)) {
        if (!forShare ||
            item.type != MaxAttachType.file ||
            source != null ||
            !_darkName(item.fileName)) {
          throw const FormatException();
        }
        return await consume(
          file,
          attachmentName(item.fileName),
          'application/octet-stream',
        );
      }
      final media = kind(item);
      final mime =
          lookupMimeType('', headerBytes: header) ??
          lookupMimeType(item.fileName ?? '') ??
          item.mimeType ??
          'application/octet-stream';
      final suffix = switch (media) {
        'image' => switch (mime) {
          'image/png' => '.png',
          'image/webp' => '.webp',
          'image/heic' => '.heic',
          'image/heif' => '.heif',
          'image/gif' => '.gif',
          'image/avif' => '.avif',
          _ => '.jpg',
        },
        'video' => windowsMediaSuffix(header, audio: false) ?? '.mp4',
        'audio' => windowsMediaSuffix(header, audio: true) ?? '.m4a',
        _ => '',
      };
      final name = attachmentName(
        item.fileName?.trim().isNotEmpty == true
            ? item.fileName
            : '$media-${item.fileId ?? DateTime.now().microsecondsSinceEpoch}$suffix',
      );
      if (!valid()) return false;

      return await consume(file, name, mime);
    } finally {
      final dir = temp;
      if (dir != null) {
        try {
          await dir.delete(recursive: true);
        } on FileSystemException {
          /* Evicted by OS. */
        }
      }
    }
  }

  Future<void> desktopAction(
    BuildContext context,
    WidgetRef ref,
    MaxAttach item, {
    required bool reveal,
    required bool Function() current,
  }) async {
    final client = ref.read(maxClientProvider);
    final account = client.myProfileId;
    bool valid() =>
        context.mounted &&
        current() &&
        account != null &&
        account > 0 &&
        client.myProfileId == account;
    if (!valid()) return;
    var ok = false;
    var cancelled = false;
    try {
      ok = await _withSource(
        ref,
        item,
        valid: valid,
        forShare: true,
        consume: (file, name, _) async {
          if (isEncryptedMedia(item) && !_darkName(file.path)) return false;
          if (reveal) {
            if (item.type != MaxAttachType.file &&
                item.localPath != file.path) {
              return false;
            }
            return OutgoingFiles.desktopFile(file, reveal: true);
          }
          final saved = await saveAttachment(
            name: name,
            source: file,
            current: valid,
          );
          cancelled = !saved;
          return saved;
        },
      );
    } catch (_) {
      // Do not disclose the local path or download URL in feedback.
    }
    if (context.mounted && valid() && !cancelled && (!ok || !reveal)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? uiText("Готово") : uiText("Файл недоступен.")),
        ),
      );
    }
  }

  static Future<List<int>> _header(File file) => file
      .openRead(0, 64)
      .fold<List<int>>(<int>[], (bytes, chunk) => bytes..addAll(chunk));
}
