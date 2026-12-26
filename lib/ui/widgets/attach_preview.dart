import 'dart:io';

import '../../core/outgoing_files.dart';

import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import '../../core/android_attachment_actions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/attach.dart';
import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import 'account_image.dart';
import 'media_player.dart';
import '../screens/photo_view_screen.dart';
import 'attachment_save.dart';

/// Превью одного MaxAttach внутри пузыря сообщения. Поддерживает PHOTO,
/// STICKER, VIDEO/VIDEO_MSG, AUDIO, FILE. Сетевые миниатюры кешируются
/// через cached_network_image; локальный файл рисуется из Image.file.
class AttachPreview extends ConsumerStatefulWidget {
  const AttachPreview({
    super.key,
    required this.attach,
    required this.chatId,
    required this.messageServerId,
    this.album = const [],
    this.onFileMenu,
    this.videoLinks,
  });
  final AttachmentContextMenu? onFileMenu;
  final VideoLinks? videoLinks;

  final MaxAttach attach;
  final List<MaxAttach> album;
  final int chatId;
  final int? messageServerId;

  @override
  ConsumerState<AttachPreview> createState() => _AttachPreviewState();
}

class _AttachPreviewState extends ConsumerState<AttachPreview> {
  static const _previewWidth = 220.0;
  static const _radius = 8.0;

  bool _transcribing = false;
  bool _saving = false;

  MaxAttach get attach => widget.attach;
  MessageMedia get media => MessageMedia(chatId, messageServerId, widget.album);
  MaxAttach? _audioFile;
  int _playRequest = 0;

  void _openFromMenu() {
    if (!mounted || _saving || attach.status == MaxAttachStatus.downloading) {
      return;
    }
    switch (attach.type) {
      case MaxAttachType.photo || MaxAttachType.sticker:
        if (!isEncryptedMedia(attach)) _openPhoto();
      case MaxAttachType.video || MaxAttachType.videoMsg:
        _play();
      case MaxAttachType.file:
        if (_audioFile == null) {
          _saveFile(open: true);
        } else {
          setState(() => _playRequest++);
        }
      case MaxAttachType.audio:
        setState(() => _playRequest++);
    }
  }

  @override
  void didUpdateWidget(covariant AttachPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chatId != oldWidget.chatId ||
        widget.messageServerId != oldWidget.messageServerId ||
        attach.rowId != oldWidget.attach.rowId ||
        attach.fileId != oldWidget.attach.fileId ||
        attach.fileName != oldWidget.attach.fileName) {
      _audioFile = null;
      _playRequest = 0;
    }
  }

  int get chatId => widget.chatId;
  int? get messageServerId => widget.messageServerId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUploading = attach.status == MaxAttachStatus.uploading;
    final isDownloading = attach.status == MaxAttachStatus.downloading;
    final isFailed = attach.status == MaxAttachStatus.failed;
    final progressBar =
        (isUploading || isDownloading)
            ? LinearProgressIndicator(
              value:
                  attach.progress > 0 && attach.progress < 1
                      ? attach.progress
                      : null,
              minHeight: 3,
            )
            : null;

    final body = switch (attach.type) {
      MaxAttachType.photo || MaxAttachType.sticker => InkWell(
        onTap: isEncryptedMedia(attach) ? null : _openPhoto,
        child: _buildImage(),
      ),
      MaxAttachType.video || MaxAttachType.videoMsg => _buildVideo(),
      MaxAttachType.audio => InlineVoicePlayer(
        key: ValueKey((
          chatId,
          messageServerId,
          attach.rowId,
          attach.fileId,
          isEncryptedMedia(attach),
          _playRequest,
        )),
        startOnOpen: _playRequest > 0,
        attach: attach,
        chatId: chatId,
        messageId: messageServerId,
      ),
      MaxAttachType.file =>
        _audioFile != null
            ? InlineVoicePlayer(
              key: ValueKey(_playRequest),
              attach: _audioFile!,
              startOnOpen: true,
              chatId: chatId,
              messageId: messageServerId,
            )
            : _buildFile(context, scheme),
    };

    final showTranscribe =
        attach.type == MaxAttachType.audio ||
        attach.type == MaxAttachType.videoMsg;

    return GestureDetector(
      onSecondaryTapUp:
          widget.onFileMenu == null
              ? null
              : (event) {
                final item = attach;
                widget.onFileMenu!(item, event.globalPosition, () {
                  if (mounted && item == attach) _openFromMenu();
                });
              },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_radius),
        child: Container(
          color: scheme.surfaceContainer,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              body,
              if (attach.status == MaxAttachStatus.waiting)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Text(
                    uiText("В очереди на отправку"),
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              if (progressBar != null) progressBar,
              if (showTranscribe && messageServerId != null)
                _transcribeBlock(scheme),
              if (isFailed) _failedBadge(scheme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _transcribeBlock(ColorScheme scheme) {
    final cached = attach.transcription;
    if (cached != null && cached.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Text(
          cached,
          style: TextStyle(
            color: scheme.onSurface,
            fontSize: 13,
            fontStyle: FontStyle.italic,
          ),
        ),
      );
    }
    final serverId = messageServerId;
    final disabled = _transcribing || serverId == null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: disabled ? null : _runTranscribe,
          icon:
              _transcribing
                  ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                  : const Icon(Icons.text_snippet_outlined, size: 16),
          label: Text(uiText("Расшифровать")),
        ),
      ),
    );
  }

  Future<void> _runTranscribe() async {
    final serverId = messageServerId;
    if (serverId == null) return;
    setState(() => _transcribing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final text = await ref
          .read(chatHistoryProvider(chatId).notifier)
          .transcribeAttach(attach, serverId);
      if (!mounted) return;
      if (text == null || text.isEmpty) {
        messenger.showSnackBar(
          SnackBar(content: Text(uiText("Расшифровка пуста"))),
        );
      }
    } catch (_) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(uiText("Не удалось получить расшифровку"))),
      );
    } finally {
      if (mounted) {
        setState(() => _transcribing = false);
      }
    }
  }

  Widget _placeholder({IconData icon = Icons.image_outlined}) {
    return Container(
      width: _previewWidth,
      height: 160,
      color: Colors.black12,
      alignment: Alignment.center,
      child: Icon(icon, size: 40, color: Colors.black54),
    );
  }

  void _openPhoto([File? file]) {
    final image = attach;
    final batch = media;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => PhotoViewScreen(attach: image, media: batch, file: file),
      ),
    );
  }

  Widget _buildImage() {
    final local = attach.localPath;
    if (local != null) {
      final f = File(local);
      if (f.existsSync()) {
        return Image.file(
          f,
          width: _previewWidth,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _placeholder(),
        );
      }
    }
    Widget fallback = _placeholder();
    for (final url
        in {
          attach.thumbnailUrl,
          attach.downloadUrl,
        }.whereType<String>().toList().reversed) {
      if (trustedMediaUri(url) == null) continue;
      fallback = AccountImage(
        imageUrl: url,
        width: _previewWidth,
        fit: BoxFit.cover,
        placeholder: _placeholder(),
        error: fallback,
      );
    }
    return fallback;
  }

  void _play() {
    MediaPlayerScreen.open(
      context,
      attach,
      chatId,
      messageServerId,
      album: widget.album,
      links: widget.videoLinks,
    );
  }

  Widget _buildVideo() {
    final poster = trustedMediaUri(attach.thumbnailUrl);
    return InkWell(
      onTap: _play,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (poster != null && !isEncryptedMedia(attach))
            AccountImage(
              imageUrl: poster.toString(),
              width: _previewWidth,
              height: 160,
              fit: BoxFit.cover,
              placeholder: _placeholder(icon: Icons.videocam_outlined),
              error: _placeholder(icon: Icons.videocam_outlined),
            )
          else
            const SizedBox(width: _previewWidth, height: 160),
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.black54,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.play_circle_fill,
              semanticLabel: uiText("Воспроизвести видео"),
              color: Colors.white,
              size: 48,
            ),
          ),
          if (attach.durationMs != null)
            Positioned(
              right: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _formatDuration(attach.durationMs!),
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _saveFile({bool open = false}) async {
    if (_saving) return;
    final client = ref.read(maxClientProvider);
    final owner = client.myProfileId;
    final chat = chatId;
    final id = messageServerId;
    final file = attach;
    bool current() =>
        mounted &&
        owner != null &&
        client.myProfileId == owner &&
        chatId == chat &&
        messageServerId == id &&
        attach.rowId == file.rowId &&
        attach.fileId == file.fileId;
    if (!current()) return;
    setState(() => _saving = true);
    try {
      var path = file.localPath;
      if (path == null || !await File(path).exists()) {
        if (!current()) return;
        if (id != null) {
          path = await ref
              .read(chatHistoryProvider(chat).notifier)
              .downloadAttach(file, id);
        } else {
          path = null;
        }
      }
      if (path == null) throw const FileSystemException();
      if (!mounted || !current()) return;
      if (!isEncryptedMedia(file)) {
        final kind = MessageMedia.kind(file);
        if (!open && (kind == 'image' || kind == 'video')) {
          await media.save(
            context,
            ref,
            file,
            source: File(path),
            current: current,
          );
          return;
        }
        if (open && kind == 'image') {
          _openPhoto(File(path));
          return;
        }
        if (open &&
            (kind == 'video' || kind == 'audio') &&
            windowsMediaSuffix(
                  await File(
                    path,
                  ).openRead(0, 12).expand((bytes) => bytes).toList(),
                  audio: kind == 'audio',
                ) !=
                null) {
          if (!mounted || !current()) return;
          final item = MaxAttach(
            type: kind == 'audio' ? MaxAttachType.audio : MaxAttachType.video,
            localPath: path,
            fileName: file.fileName,
            fileId: file.fileId,
            rowId: file.rowId,
            mimeType: file.mimeType,
            durationMs: file.durationMs,
          );
          if (kind == 'audio') {
            setState(() => _audioFile = item);
          } else {
            final group =
                widget.album
                    .map((entry) => identical(file, entry) ? item : entry)
                    .toList();
            MediaPlayerScreen.open(
              context,
              item,
              chat,
              id,
              album: group,
              links: widget.videoLinks,
            );
          }
          return;
        }
        if (!mounted || !current()) return;
        if (open && Theme.of(context).platform == TargetPlatform.windows) {
          if (!await OutgoingFiles.desktopFile(File(path), reveal: false) &&
              mounted &&
              current()) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  uiText(
                    "Не удалось открыть файл. Сохраните его и выберите приложение.",
                  ),
                ),
              ),
            );
          }
          return;
        }
        if (open &&
            await AndroidAttachmentActions.openDocument(
              path: path,
              name: file.fileName ?? 'file',
              mimeType:
                  lookupMimeType(file.fileName ?? '') ??
                  file.mimeType ??
                  'application/octet-stream',
            )) {
          return;
        }
      }
      final saved = await saveAttachment(
        name: file.fileName,
        source: File(path),
        current: current,
      );
      if (mounted && saved && current()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(uiText("Готово"))));
      }
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Не удалось сохранить копию."))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildFile(BuildContext context, ColorScheme scheme) {
    final name =
        (attach.fileName?.trim().isNotEmpty == true)
            ? attach.fileName!
            : uiText("Файл");
    final sizeLabel = attach.size != null ? _formatSize(attach.size!) : null;
    final isDownloading = attach.status == MaxAttachStatus.downloading;

    return InkWell(
      onTap: isDownloading || _saving ? null : () => _saveFile(open: true),
      child: Container(
        width: _previewWidth,
        padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
        child: Row(
          children: [
            Icon(
              Icons.insert_drive_file_outlined,
              size: 24,
              color: scheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (sizeLabel != null)
                    Text(
                      sizeLabel,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: uiText("Сохранить копию"),
              onPressed: isDownloading || _saving ? null : _saveFile,
              icon:
                  _saving
                      ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                      : const Icon(Icons.save_alt),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failedBadge(ColorScheme scheme) {
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        messageServerId != null
            ? uiText("Ошибка")
            : attach.type == MaxAttachType.audio
            ? uiText("Не удалось загрузить аудио")
            : switch (attach.uploadIssue) {
              UploadIssue.connection => uiText(
                "Загрузка прервалась. Проверьте связь.",
              ),
              UploadIssue.timeout => uiText("MAX не ответил вовремя"),
              UploadIssue.http => uiText("Ошибка загрузки (HTTP {0})", [
                attach.httpStatus,
              ]),
              UploadIssue.rejected => uiText("MAX отклонил загрузку файла"),
              UploadIssue.processing => uiText("MAX не смог обработать файл"),
              UploadIssue.incomplete => uiText("Файл загружен не полностью"),
              UploadIssue.invalidTicket => uiText(
                "MAX не выдал данные для загрузки",
              ),
              UploadIssue.missing => uiText(
                "Файл недоступен или изменён. Выберите заново.",
              ),
              UploadIssue.cache => uiText(
                "Не удалось создать копию. Проверьте свободное место.",
              ),
              _ => uiText("Не удалось загрузить файл"),
            },
        style: TextStyle(color: scheme.onErrorContainer, fontSize: 12),
      ),
    );
  }

  static String _formatDuration(int ms) {
    final s = (ms ~/ 1000);
    final m = s ~/ 60;
    final r = s % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
