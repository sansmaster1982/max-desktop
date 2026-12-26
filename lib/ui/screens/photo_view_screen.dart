import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/outgoing_files.dart';
import '../../data/max/models/attach.dart';
import '../../state/providers.dart';
import '../widgets/account_image.dart';
import '../widgets/media_player.dart';

/// Полноэкранный просмотр одной фотографии/кадра видео. Pinch-to-zoom
/// через [InteractiveViewer]. Источник — локальный файл, если он есть,
/// иначе thumbnail/download URL.
class PhotoViewScreen extends ConsumerStatefulWidget {
  const PhotoViewScreen({
    super.key,
    required this.attach,
    this.media,
    this.file,
  });
  final MessageMedia? media;
  final File? file;

  final MaxAttach attach;

  @override
  ConsumerState<PhotoViewScreen> createState() => _PhotoViewState();
}

class _PhotoViewState extends ConsumerState<PhotoViewScreen> {
  MaxAttach get attach => widget.attach;
  bool _saving = false;

  Future<void> _save() async {
    if (_saving || isEncryptedMedia(attach)) return;
    final image = attach;
    setState(() => _saving = true);
    try {
      await (widget.media ?? const MessageMedia(0, null, [])).save(
        context,
        ref,
        image,
        source: widget.file,
        current: () => mounted && attach == image,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          attach.fileName ?? uiText("Фото"),
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          if (widget.media != null &&
              OutgoingFiles.supported &&
              !isEncryptedMedia(attach))
            IconButton(
              tooltip: uiText("Поделиться"),
              icon: const Icon(Icons.share_outlined),
              onPressed:
                  _saving
                      ? null
                      : () {
                        final media = widget.media!;
                        final image = attach;
                        shareMessageFiles(
                          context,
                          ref,
                          [
                            MessageMedia(media.chatId, media.messageId, [
                              image,
                            ]),
                          ],
                          current: () => mounted && image == attach,
                          viewerSource: widget.file,
                        );
                      },
            ),
          if (!isEncryptedMedia(attach))
            IconButton(
              tooltip: uiText("Сохранить копию"),
              onPressed: _saving ? null : _save,
              icon:
                  _saving
                      ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                      : const Icon(Icons.save_alt),
            ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 1,
          maxScale: 5,
          child: _buildImage(),
        ),
      ),
    );
  }

  Widget _buildImage() {
    final local = widget.file?.path ?? attach.localPath;
    final owner = ref.watch(maxClientProvider).myProfileId;
    Widget fallback = _placeholder();
    for (final url
        in {
          attach.downloadUrl,
          attach.thumbnailUrl,
        }.whereType<String>().toList().reversed) {
      if (accountImageKey(owner, url) == null ||
          attach.type == MaxAttachType.file) {
        continue;
      }
      fallback = AccountImage(
        imageUrl: url,
        fit: BoxFit.contain,
        placeholder: const Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
        error: fallback,
      );
    }
    if (local != null && File(local).existsSync()) {
      return Image.file(
        File(local),
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => fallback,
      );
    }
    return fallback;
  }

  Widget _placeholder() {
    return const Center(
      child: Icon(Icons.broken_image_outlined, size: 64, color: Colors.white54),
    );
  }
}
