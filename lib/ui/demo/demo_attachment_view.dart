import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../data/max/models/message.dart';
import '../../l10n/strings.dart';
import 'demo_attachment.dart';
import 'demo_voice.dart';

String _details(DemoAttachment item) {
  if (item.isVoice) return demoDuration(Duration(milliseconds: item.voiceMs!));
  final size = item.bytes.length;
  if (size < 1024) return uiText('{0} Б', [size]);
  final mb = size >= 1024 * 1024;
  final n = (size / (mb ? 1024 * 1024 : 1024)).toStringAsFixed(1);
  return "${uiLanguage == 'ru' ? n.replaceAll('.', ',') : n} ${mb ? uiText('МБ') : uiText('КБ')}";
}

Future<bool?> showDemoAttachment(
  BuildContext context,
  DemoAttachment item, {
  bool confirm = false,
}) {
  final theme = Theme.of(context);
  final text = item.textPreview;
  return showModalBottomSheet<bool>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .9,
      maxWidth: 600,
    ),
    builder: (sheet) {
      void close(bool value) {
        if (ModalRoute.isCurrentOf(sheet) == true) Navigator.pop(sheet, value);
      }

      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          key: const Key('demoPreview'),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.name,
                style: theme.textTheme.titleMedium,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              Text(_details(item), style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              if (item.isVoice)
                DemoVoicePlayer(clip: item)
              else if (item.isImage)
                _Photo(key: ObjectKey(item), item: item)
              else if (text != null)
                Text(text, maxLines: 12, overflow: TextOverflow.ellipsis)
              else
                Text(uiText('Для этого файла нет предпросмотра.')),
              const SizedBox(height: 12),
              if (confirm)
                Text(
                  uiText('Копия останется только в учебном профиле до выхода.'),
                ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton(
                    key: const Key('demoPreviewClose'),
                    onPressed: () => close(false),
                    child: Text(confirm ? uiText('Отмена') : uiText('Закрыть')),
                  ),
                  if (confirm)
                    FilledButton(
                      key: const Key('demoPreviewSend'),
                      onPressed: () => close(true),
                      child: Text(uiText('Отправить')),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class DemoAttachmentBubble extends StatelessWidget {
  const DemoAttachmentBubble({
    super.key,
    required this.item,
    required this.message,
    required this.onOpen,
    required this.onActions,
  });
  final DemoAttachment item;
  final MaxMessage message;
  final VoidCallback onOpen;
  final VoidCallback onActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(
        DateTime.fromMillisecondsSinceEpoch(message.timeMs),
      ),
      alwaysUse24HourFormat: true,
    );
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(34, 3, 10, 3),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Material(
            borderRadius: BorderRadius.circular(14),
            color: theme.colorScheme.primaryContainer,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onOpen,
              onLongPress: onActions,
              onSecondaryTap: onActions,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 0, 10),
                child: Row(
                  children: [
                    Icon(
                      item.isVoice
                          ? Icons.play_circle
                          : item.isImage
                          ? Icons.photo_outlined
                          : Icons.description_outlined,
                      semanticLabel:
                          item.isVoice
                              ? uiText('Воспроизвести аудио')
                              : item.isImage
                              ? uiText('Фото')
                              : uiText('Файл'),
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (message.replyToPreview case final String reply)
                            Text(
                              '↪ $reply',
                              style: theme.textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                          Text(
                            '${_details(item)}  ·  $time',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: uiText('Действия с сообщением'),
                      onPressed: onActions,
                      icon: const Icon(Icons.more_vert),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Photo extends StatefulWidget {
  const _Photo({super.key, required this.item});
  final DemoAttachment item;
  @override
  State<_Photo> createState() => _PhotoState();
}

class _PhotoState extends State<_Photo> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  // Decode one bounded frame without keeping private media in ImageCache.
  Future<void> _decode() async {
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(widget.item.bytes),
        getTargetSize: (width, height) {
          if (width * height > 50000000) throw const FormatException();
          if (width > height && width > 1200) {
            return const ui.TargetImageSize(width: 1200);
          }
          if (height > 1200) return const ui.TargetImageSize(height: 1200);
          return const ui.TargetImageSize();
        },
      );
      final image = (await codec.getNextFrame()).image;
      if (mounted) {
        setState(() => _image = image);
      } else {
        image.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return Text(uiText('Для этого файла нет предпросмотра.'));
    if (_image == null) return const LinearProgressIndicator();
    return Semantics(
      image: true,
      label: widget.item.name,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .4,
        ),
        child: RawImage(image: _image, fit: BoxFit.contain),
      ),
    );
  }
}
