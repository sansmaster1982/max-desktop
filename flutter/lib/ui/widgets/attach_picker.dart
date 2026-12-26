import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/dark_message.dart';
import '../../data/max/models/attach.dart';
import '../../data/max/models/upload_input.dart';

enum AttachSource {
  gallery('Галерея', Icons.photo_library_outlined, Color(0xff8771e8)),
  file('Файл', Icons.insert_drive_file_outlined, Color(0xff169b78)),
  photo('Снять фото', Icons.photo_camera_outlined, Color(0xff007aff)),
  video('Снять видео', Icons.videocam_outlined, Color(0xffe84b75));

  const AttachSource(this._title, this.icon, this.color);
  final String _title;
  String get title => uiText(_title);
  final IconData icon;
  final Color color;
}

typedef AttachmentSelector = Future<List<XFile>> Function(AttachSource);
typedef _Preview =
    ({UploadInput input, MaxAttachType previewType, int size, String? error});

/// Нативный выбор даёт только локальные пути. Вернуть их в чат можно
/// исключительно кнопкой отправки в окне предпросмотра.
class AttachPicker extends StatefulWidget {
  const AttachPicker._(
    this.protected,
    this.camera,
    this.pick,
    this.dropped,
    this.recipient,
  );
  final String? recipient;
  final bool protected;
  final bool camera;
  final AttachmentSelector pick;
  final List<XFile>? dropped;

  static Future<List<UploadInput>> show(
    BuildContext context, {
    bool protected = false,
    bool camera = false,
    AttachmentSelector pick = _pick,
    List<XFile>? dropped,
    String? recipient,
  }) async {
    final result = await showModalBottomSheet<List<UploadInput>>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      builder:
          (_) => AttachPicker._(protected, camera, pick, dropped, recipient),
    );
    return result ?? const [];
  }

  static Future<List<XFile>> _pick(AttachSource source) async {
    switch (source) {
      case AttachSource.gallery:
        if (defaultTargetPlatform == TargetPlatform.windows) {
          final files = await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: const [
              'jpg',
              'jpeg',
              'png',
              'gif',
              'webp',
              'bmp',
              'heic',
              'avif',
              'mp4',
              'm4v',
              'mov',
              'avi',
              'mkv',
              'webm',
              'mpeg',
              'wmv',
            ],
            allowMultiple: true,
            allowCompression: false,
            lockParentWindow: true,
          );
          return files?.xFiles ?? const [];
        }
        // Keep the system picker's local file. No resize or quality override.
        return ImagePicker().pickMultipleMedia(requestFullMetadata: false);
      case AttachSource.photo:
      case AttachSource.video:
        final picker = ImagePicker();
        final x =
            source == AttachSource.photo
                ? await picker.pickImage(
                  source: ImageSource.camera,
                  requestFullMetadata: false,
                )
                : await picker.pickVideo(source: ImageSource.camera);
        return x == null ? const [] : [x];
      case AttachSource.file:
        final files = await FilePicker.platform.pickFiles(
          allowMultiple: true,
          allowCompression: false,
          lockParentWindow: defaultTargetPlatform == TargetPlatform.windows,
        );
        return files?.xFiles ?? const [];
    }
  }

  @override
  State<AttachPicker> createState() => _AttachPickerState();
}

class _AttachPickerState extends State<AttachPicker> {
  bool get _windows => defaultTargetPlatform == TargetPlatform.windows;
  final _items = <_Preview>[];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.dropped != null || (widget.camera && !_windows)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          _choose(
            widget.recipient != null
                ? AttachSource.gallery
                : widget.dropped != null
                ? AttachSource.file
                : AttachSource.photo,
            direct: true,
          );
        }
      });
    }
  }

  Future<AttachSource?> _fileSource() {
    final scheme = Theme.of(context).colorScheme;
    return showModalBottomSheet<AttachSource>(
      context: context,
      backgroundColor: scheme.surfaceContainerHighest,
      showDragHandle: false,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) {
        Widget action(String label, [AttachSource? source]) => TextButton(
          onPressed: () {
            if (ModalRoute.isCurrentOf(sheet) == true) {
              Navigator.pop(sheet, source);
            }
          },
          style: TextButton.styleFrom(
            foregroundColor: source == null ? scheme.error : scheme.onSurface,
            textStyle: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
            minimumSize: const Size.fromHeight(52),
            shape: const RoundedRectangleBorder(),
          ),
          child: Text(label, textAlign: TextAlign.center),
        );
        return SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            children: [
              action(uiText("Из галереи"), AttachSource.gallery),
              action(uiText("Открыть файловый менеджер"), AttachSource.file),
              action(uiText("Отменить")),
            ],
          ),
        );
      },
    );
  }

  Future<_Preview> _preview(
    XFile file,
    AttachSource picker, {
    required bool asFile,
  }) async {
    if (file.path.isEmpty) throw const FormatException();
    final media = UploadInput.fromPath(file.path);
    final encrypted = file.path.toLowerCase().endsWith('.darkm');
    final input =
        asFile
            ? UploadInput(
              path: media.path,
              fileName: media.fileName,
              type: MaxAttachType.file,
              mimeType:
                  encrypted
                      ? 'application/octet-stream'
                      : media.mimeType ?? 'application/octet-stream',
            )
            : media;
    final size = await file.length();
    final limit =
        encrypted ? DarkMessage.maxPayloadBytes : DarkMessage.maxFileBytes;
    final error =
        size <= 0
            ? uiText("Пустой файл")
            : widget.protected && size > limit
            ? uiText("Для Dark Message нужен файл до 64 МБ")
            : null;
    return (
      input: input,
      previewType:
          picker == AttachSource.file ? MaxAttachType.file : media.type,
      size: size,
      error: error,
    );
  }

  Future<void> _choose(AttachSource source, {bool direct = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // The top-level choice controls delivery. The second choice only
      // selects where to browse, so a gallery image can be sent as FILE.
      final asFile = source == AttachSource.file;
      final picker = asFile && !_windows ? await _fileSource() : source;
      if (!mounted ||
          picker == null ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final files =
          direct && widget.dropped != null
              ? widget.dropped!
              : await widget.pick(picker);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (files.isEmpty && direct) {
        Navigator.pop(context);
        return;
      }
      final previews = <_Preview>[];
      for (final file in files) {
        if (!mounted) return;
        previews.add(await _preview(file, picker, asFile: asFile));
      }
      if (mounted) _items.addAll(previews);
    } catch (_) {
      // Ошибки плагинов могут содержать путь или имя личного файла.
      _error =
          source == AttachSource.photo || source == AttachSource.video
              ? uiText("Не удалось снять. Проверьте доступ к камере.")
              : uiText(
                "Не удалось открыть выбранные файлы. Попробуйте ещё раз.",
              );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _send() {
    if (_busy ||
        _items.isEmpty ||
        _items.any((i) => i.error != null) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _busy = true;
    Navigator.pop(context, _items.map((item) => item.input).toList());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final columns =
        _windows || MediaQuery.textScalerOf(context).scale(13) > 16 ? 2 : 4;
    final optionWidth = ((MediaQuery.sizeOf(context).width - 16) / columns)
        .clamp(72.0, 144.0);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.recipient != null)
            ListTile(
              leading: Icon(
                widget.protected ? Icons.lock_outline : Icons.lock_open,
              ),
              title: Text(
                widget.recipient!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                widget.protected
                    ? uiText("Шифрование включено")
                    : uiText("Без шифрования"),
              ),
            ),
          if (_items.isEmpty)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  children: [
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        for (final source
                            in _windows
                                ? const [
                                  AttachSource.gallery,
                                  AttachSource.file,
                                ]
                                : AttachSource.values)
                          SizedBox(
                            width: optionWidth,
                            child: TextButton(
                              onPressed: _busy ? null : () => _choose(source),
                              style: TextButton.styleFrom(
                                foregroundColor: scheme.onSurface,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                              ),
                              child: Column(
                                children: [
                                  CircleAvatar(
                                    radius: 25,
                                    backgroundColor: source.color,
                                    child: Icon(
                                      source.icon,
                                      size: 27,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    source.title,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (_busy && ModalRoute.isCurrentOf(context) == true)
                      const LinearProgressIndicator(),
                    if (_error != null)
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.error),
                      ),
                  ],
                ),
              ),
            )
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _items.length,
                itemBuilder: (_, i) {
                  final item = _items[i];
                  final name = item.input.fileName!;
                  return ListTile(
                    leading: _thumbnail(item),
                    title: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      item.error ?? _size(item.size),
                      style: TextStyle(
                        color:
                            item.error == null
                                ? scheme.onSurfaceVariant
                                : scheme.error,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: uiText("Убрать {0}", [name]),
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => _items.remove(item)),
                    ),
                  );
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(uiText("Отмена")),
                ),
                if (_items.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed:
                          _items.any((i) => i.error != null) ? null : _send,
                      icon: Icon(
                        widget.protected
                            ? Icons.lock_outline
                            : Icons.send_rounded,
                        size: 19,
                      ),
                      label: Text(
                        widget.protected
                            ? uiText("Зашифровать и отправить")
                            : uiText("Отправить ({0})", [_items.length]),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static Widget _thumbnail(_Preview item) {
    final icon = Icon(
      item.previewType == MaxAttachType.video
          ? Icons.movie_outlined
          : Icons.description_outlined,
    );
    return SizedBox.square(
      dimension: 46,
      child:
          item.previewType == MaxAttachType.photo
              ? ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: Image.file(
                  File(item.input.path),
                  fit: BoxFit.cover,
                  cacheWidth: 144,
                  errorBuilder: (_, _, _) => icon,
                ),
              )
              : icon,
    );
  }

  static String _size(int bytes) {
    if (bytes < 1024) return uiText("{0} Б", [bytes]);
    final mb = bytes >= 1024 * 1024;
    final n = (bytes / (mb ? 1024 * 1024 : 1024)).toStringAsFixed(1);
    return "${n.replaceAll('.', ',')} ${mb ? uiText("МБ") : uiText("КБ")}";
  }
}
