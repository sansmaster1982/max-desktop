import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/android_attachment_actions.dart';
import '../../core/attachment_name.dart';
import '../../core/dark_message.dart';
import '../../core/private_media.dart';
import '../../data/max/models/attach.dart';
import '../../state/chats_controller.dart';
import '../../state/dark_chat.dart';
import 'attachment_save.dart';
import 'media_player.dart';

class DarkText extends StatefulWidget {
  const DarkText({
    super.key,
    required this.dark,
    required this.packet,
    required this.color,
    required this.footer,
    required this.metaColor,
  });
  final DarkChat dark;
  final String packet;
  final Color color;
  final Color metaColor;
  final Widget footer;
  @override
  State<DarkText> createState() => _DarkTextState();
}

class _DarkTextState extends State<DarkText> {
  late final _revision = widget.dark.revision;
  late final _reading = widget.dark.reveal(
    widget.packet,
    _revision,
    () => mounted,
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _reading,
      builder: (context, snapshot) {
        final plain = widget.dark.current(_revision) ? snapshot.data : null;
        return Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(
              plain ??
                  (snapshot.connectionState == ConnectionState.done
                      ? uiText("Не удалось расшифровать. Проверьте пароль.")
                      : uiText("Расшифровка…")),
              style: TextStyle(color: widget.color, fontSize: 16, height: 1.28),
            ),
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (plain != null)
                  Tooltip(
                    message: uiText("Расшифровано в Dark Message"),
                    child: Icon(
                      Icons.lock_rounded,
                      size: 13,
                      color: widget.metaColor,
                    ),
                  ),
                widget.footer,
              ],
            ),
          ],
        );
      },
    );
  }
}

class DarkAttachment extends ConsumerStatefulWidget {
  const DarkAttachment({
    super.key,
    required this.dark,
    required this.attach,
    required this.chatId,
    required this.messageId,
    this.onFileMenu,
  });
  final AttachmentContextMenu? onFileMenu;
  final DarkChat dark;
  final MaxAttach attach;
  final int chatId;
  final int? messageId;

  @override
  ConsumerState<DarkAttachment> createState() => _DarkAttachmentState();
}

class _DarkAttachmentState extends ConsumerState<DarkAttachment> {
  late final _revision = widget.dark.revision;
  late final AppLifecycleListener _lifecycle;
  bool _busy = false;
  bool _decrypting = false;
  int _generation = 0;
  RevealedFile? _audio;
  bool _voiceWithChatKey = false;
  bool _readerOpen = false;
  bool Function()? _consumeOpenRequest;
  String? _path;

  bool get _hasAccess =>
      mounted && widget.dark.current(_revision) && widget.dark.writable;
  bool _current(int generation) => generation == _generation && _hasAccess;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onPause: () {
        // Android can pause the activity while its PIN prompt is in front.
        // Preserve only the empty, pending reader, never a playing voice.
        if (Platform.isAndroid &&
            _readerOpen &&
            _audio == null &&
            !widget.dark.unlocked &&
            widget.dark.previewPromptActive) {
          return;
        }
        _hide();
      },
      onHide: Platform.isWindows ? _hide : null,
    );
    widget.dark.addListener(_changed);
  }

  void _changed() {
    if (!widget.dark.current(_revision) || !widget.dark.writable) _hide();
  }

  void _clear() {
    _generation++;
    final bytes = _audio?.data;
    bytes?.fillRange(0, bytes.length, 0);
    _audio = null;
    _voiceWithChatKey = false;
    _consumeOpenRequest = null;
    _decrypting = false;
    _busy = false;
  }

  void _hide() {
    if (mounted) setState(_clear);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.dark.removeListener(_changed);
    _clear();
    super.dispose();
  }

  Future<String> _obtain(int generation) async {
    final attach = widget.attach;
    if ((attach.size ?? 0) > DarkMessage.maxPayloadBytes) {
      throw DarkChatError(uiText("Слишком большой файл."));
    }
    var path = _path ?? attach.localPath;
    if (path == null || !await File(path).exists()) {
      if (!_current(generation)) throw const FormatException();
      final id = widget.messageId;
      if (id == null) throw DarkChatError(uiText("Файл ещё не отправлен."));
      path = await ref
          .read(chatHistoryProvider(widget.chatId).notifier)
          .downloadAttach(attach, id);
    }
    if (path == null || !_current(generation)) {
      throw DarkChatError(uiText("Файл недоступен."));
    }
    return _path = path;
  }

  Future<RevealedFile> _voice() async {
    final generation = _generation;
    if (!_current(generation)) throw const FormatException();
    final existing = _audio;
    if (existing != null) {
      // When the chat key is available, no need to keep a second copy in
      // the bubble after the player takes it. Replay opens the envelope.
      if (_voiceWithChatKey) _audio = null;
      return existing;
    }
    final path = await _obtain(generation);
    final file = await widget.dark.openFile(path, _revision);
    if (!_current(generation) || privateVoiceSuffix(file) == null) {
      file.data.fillRange(0, file.data.length, 0);
      throw const FormatException();
    }
    return file;
  }

  Future<void> _open() async {
    final generation = _generation;
    if (!_current(generation) || _busy) return;
    final request = requestVoiceAfterOpen(ref);
    bool consume() => request() && _current(generation);
    setState(() => _busy = true);
    try {
      final path = await _obtain(generation);
      if (!mounted || !_current(generation)) return;
      // The wire name deliberately hides the type. Identify incoming voice
      // notes only after authenticating the document with the current chat key.
      RevealedFile? file;
      final unlocked = widget.dark.unlocked;
      if (unlocked) {
        setState(() => _decrypting = true);
        try {
          file = await widget.dark.openFile(path, _revision);
        } on FormatException {
          // A previous password may have been used for this one document.
        }
      }
      if (!mounted || !_current(generation)) {
        file?.data.fillRange(0, file.data.length, 0);
        return;
      }
      if (file != null && privateVoiceSuffix(file) != null) {
        _voiceWithChatKey = true;
        _consumeOpenRequest = consume;
        _audio = file;
        return;
      }
      // The modal now owns the interaction and shows its own progress.
      setState(() {
        _busy = false;
        _decrypting = false;
      });
      _readerOpen = true;
      final RevealedFile? voice;
      try {
        voice = await showDialog<RevealedFile>(
          context: context,
          builder:
              (_) => _Reader(
                dark: widget.dark,
                revision: _revision,
                path: path,
                initial: file,
                wrongPassword: unlocked && file == null,
                stillHere: () => mounted && widget.dark.current(_revision),
              ),
        );
      } finally {
        _readerOpen = false;
      }
      if (_current(generation) && voice != null) {
        _consumeOpenRequest = consume;
        _audio = voice;
      } else if (voice != null) {
        voice.data.fillRange(0, voice.data.length, 0);
      }
    } catch (error) {
      if (mounted && _current(generation)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is DarkChatError
                  ? error.message
                  : uiText("Не удалось получить файл."),
            ),
          ),
        );
      }
    } finally {
      if (_current(generation)) {
        setState(() {
          _busy = false;
          _decrypting = false;
        });
      }
    }
  }

  Future<void> _export() async {
    final generation = _generation;
    if (_busy || !_current(generation)) return;
    setState(() => _busy = true);
    try {
      if (!await confirmDecryptedCopy(context) || !_current(generation)) return;
      final file = await _voice();
      final saved = await saveAttachment(
        name: file.name,
        bytes: file.data,
        current: () => _current(generation),
      );
      // Android can pause the app while the picker owns the staged copy.
      // The resulting generation may report success, never restart playback.
      if (mounted &&
          saved &&
          _hasAccess &&
          ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Копия сохранена без шифрования."))),
        );
      }
    } catch (_) {
      if (mounted && _current(generation)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Не удалось сохранить копию."))),
        );
      }
    } finally {
      if (_current(generation)) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.attach;
    return GestureDetector(
      onSecondaryTapUp:
          widget.onFileMenu == null
              ? null
              : (details) =>
                  widget.onFileMenu!(item, details.globalPosition, () {
                    if (mounted && item == widget.attach) _open();
                  }),
      child: _content(context),
    );
  }

  Widget _content(BuildContext context) {
    final attach = widget.attach;
    final duration = widget.dark.voiceDuration(attach.fileName);
    if (_current(_generation) &&
        (_audio != null || duration != null || _voiceWithChatKey)) {
      return Row(
        children: [
          Expanded(
            child: InlineVoicePlayer(
              attach: attach.copyWith(durationMs: duration),
              chatId: widget.chatId,
              messageId: widget.messageId,
              privateVoice: _voice,
              consumeOpenRequest: _consumeOpenRequest,
            ),
          ),
          Icon(
            Icons.lock_outline,
            size: 16,
            semanticLabel: uiText("Расшифровано в Dark Message"),
          ),
          IconButton(
            tooltip: uiText("Сохранить копию"),
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.save_alt),
          ),
        ],
      );
    }
    final waiting =
        _busy ||
        attach.status == MaxAttachStatus.waiting ||
        attach.status == MaxAttachStatus.downloading ||
        attach.status == MaxAttachStatus.uploading;
    return OutlinedButton.icon(
      icon:
          waiting
              ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : const Icon(Icons.lock_outline),
      label: Text(
        _decrypting
            ? uiText("Расшифровка…")
            : waiting
            ? uiText("Загрузка…")
            : uiText("Открыть .darkm"),
      ),
      onPressed: !_current(_generation) || waiting ? null : _open,
    );
  }
}

Future<void> showDarkReader(
  BuildContext context, {
  required DarkChat dark,
  String? packet,
  String? path,
}) {
  final revision = dark.revision;
  return showDialog<void>(
    context: context,
    builder:
        (_) => _Reader(
          dark: dark,
          revision: revision,
          packet: packet,
          path: path,
          stillHere: () => context.mounted,
        ),
  );
}

class _Reader extends StatefulWidget {
  const _Reader({
    required this.dark,
    required this.revision,
    required this.stillHere,
    this.packet,
    this.path,
    this.initial,
    this.wrongPassword = false,
  });
  final RevealedFile? initial;
  final bool Function() stillHere;
  final bool wrongPassword;
  final DarkChat dark;
  final Object revision;
  final String? packet;
  final String? path;
  @override
  State<_Reader> createState() => _ReaderState();
}

enum _Destination { gallery, folder }

class _ReaderState extends State<_Reader> {
  final _password = TextEditingController();
  String? _name;
  String? _mediaType;
  Uint8List? _data;
  String? _text;
  ui.Image? _image;
  bool _busy = false;
  bool _requestingPreview = false;
  bool _error = false;
  bool _hidden = false;
  late final AppLifecycleListener _lifecycle;

  bool get _current =>
      mounted &&
      widget.stillHere() &&
      widget.dark.current(widget.revision) &&
      widget.dark.writable;
  bool get _valid => !_hidden && _current;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onPause: _pause,
      onHide: Platform.isWindows ? _pause : null,
    );
    widget.dark.addListener(_hide);
    _error = widget.wrongPassword;
    if (widget.path != null && widget.initial != null) {
      _read(useChatKey: true);
    } else if (_valid && !widget.dark.unlocked && widget.dark.canResume) {
      // Only an explicit click on this item can initiate authentication.
      // Rebuilds, including those caused by the prompt, never ask again.
      _busy = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _readSaved();
      });
    }
  }

  void _clear() {
    _password.clear();
    _image?.dispose();
    _image = null;
    _name = null;
    _mediaType = null;
    _data?.fillRange(0, _data!.length, 0);
    _data = null;
    _text = null;
  }

  void _pause() {
    if (Platform.isAndroid &&
        _requestingPreview &&
        widget.dark.previewPromptActive) {
      return;
    }
    _hidden = true;
    _hide();
  }

  void _hide() {
    if (!_valid && mounted) setState(_clear);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.dark.removeListener(_hide);
    _clear();
    _password.dispose();
    super.dispose();
  }

  Future<void> _readSaved() async {
    try {
      if (!_active) return;
      _requestingPreview = true;
      final packet = widget.packet;
      if (packet != null) {
        final text = await widget.dark.previewSavedText(
          packet,
          widget.revision,
          () => _active,
        );
        if (_active) _text = text;
      } else if (widget.path != null) {
        final file = await widget.dark.previewSavedFile(
          widget.path!,
          widget.revision,
          () => _active,
        );
        if (file != null) await _present(file);
      }
    } catch (_) {
      // An unavailable device prompt or a different password on an older
      // message still allows a manual attempt for this item only.
    } finally {
      _requestingPreview = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _present(RevealedFile file, {bool initial = false}) async {
    if (!_valid || (!initial && !_active)) {
      file.data.fillRange(0, file.data.length, 0);
      return;
    }
    if (privateVoiceSuffix(file) != null) {
      Navigator.of(context).pop(file);
      return;
    }
    await _preview(file.name, file.data);
  }

  Future<void> _read({bool useChatKey = false}) async {
    if (!_valid || _busy) return;
    setState(() => _busy = true);
    final password = useChatKey ? null : _password.text;
    _password.clear();
    try {
      if (widget.packet != null) {
        final text = await DarkMessage.decryptText(widget.packet!, password!);
        if (_active) _text = text;
      } else {
        final file =
            widget.initial ??
            await widget.dark.openFile(
              widget.path!,
              widget.revision,
              password: password,
            );
        await _present(file, initial: widget.initial != null);
      }
    } catch (_) {
      _error = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Preview in memory only. RawImage avoids retaining a decrypted
  // thumbnail in Flutter's global image cache.
  Future<void> _preview(String name, Uint8List bytes) async {
    _name = attachmentName(name);
    _data = bytes;
    final mime = lookupMimeType(name, headerBytes: bytes);
    if (mime?.startsWith('image/') == true) {
      _mediaType = mime;
      final codec = await ui.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        getTargetSize: (width, height) {
          if (width * height > 50000000) throw const FormatException();
          if (width > height && width > 2048) {
            return const ui.TargetImageSize(width: 2048);
          }
          if (height > 2048) return const ui.TargetImageSize(height: 2048);
          return const ui.TargetImageSize();
        },
      );
      try {
        final image = (await codec.getNextFrame()).image;
        if (_valid) {
          _image = image;
        } else {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } else if (mime?.startsWith('video/') == true || mime == 'audio/weba') {
      // WebM video and audio share an EBML header.
      final video = mime == 'audio/weba' ? lookupMimeType(name) : mime;
      if (video?.startsWith('video/') == true) _mediaType = video;
    } else if (bytes.length <= 262144 && !bytes.contains(0)) {
      try {
        _text = utf8.decode(bytes);
      } on FormatException {
        // Binary files do not have a text preview.
      }
    }
  }

  Future<_Destination?> _confirmExport() async {
    if (defaultTargetPlatform != TargetPlatform.android || _mediaType == null) {
      return await confirmDecryptedCopy(context) ? _Destination.folder : null;
    }
    return showDialog<_Destination>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(uiText("Сохранить без шифрования?")),
            content: Text(
              uiText(
                "Копия будет доступна без пароля в галерее или выбранной папке.",
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText("Отмена")),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, _Destination.folder),
                child: Text(uiText("Выбрать папку")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, _Destination.gallery),
                child: Text(uiText("Сохранить в галерею")),
              ),
            ],
          ),
    );
  }

  bool get _active => _valid && ModalRoute.of(context)?.isCurrent == true;

  Future<_Destination?> _save(_Destination destination) async {
    if (destination == _Destination.folder) {
      final saved = await saveAttachment(
        name: _name,
        bytes: _data,
        current: () => _active,
      );
      return saved ? _Destination.folder : null;
    }

    final cache = await getTemporaryDirectory();
    if (!_active) return null;
    final staged = await PrivateMedia.create(
      cache: cache,
      name: 'media',
      bytes: _data,
    );
    try {
      if (!_active) return null;
      final savedToGallery = await AndroidAttachmentActions.saveToGallery(
        path: staged.file.path,
        name: _name!,
        mimeType: _mediaType!,
      );
      if (savedToGallery) return _Destination.gallery;
      if (!_active) return null;
      // The Android picker can use the same private file when MediaStore
      // isn't available. Keep it only until the native copy finishes.
      final saved = await saveAttachment(
        name: _name,
        source: staged.file,
        current: () => _active,
      );
      return saved ? _Destination.folder : null;
    } finally {
      await staged.dispose();
    }
  }

  Future<void> _export() async {
    if (_busy || !_active || _data == null) return;
    final choice = await _confirmExport();
    if (!mounted || choice == null || !_active || _data == null) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = switch (await _save(choice)) {
        _Destination.gallery => uiText(
          "Копия сохранена в галерее без шифрования.",
        ),
        _Destination.folder => uiText("Копия сохранена без шифрования."),
        null => null,
      };
    } catch (_) {
      message = uiText("Не удалось сохранить копию.");
    }
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      setState(() => _busy = false);
      return;
    }
    // The native picker pauses Android, clearing the preview. Report only
    // the outcome, even on return from pause, and never restore plaintext.
    if (_current && message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    if (_hidden || message != null) {
      _clear();
      Navigator.pop(context);
    } else {
      setState(() => _busy = false);
    }
  }

  Widget _photo(ui.Image image) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          tooltip: uiText("Закрыть"),
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(_name!, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            onPressed: _export,
            icon: const Icon(Icons.download_rounded),
            label: Text(uiText("Скачать")),
          ),
        ],
      ),
      body: SizedBox.expand(
        child: InteractiveViewer(
          minScale: 1,
          maxScale: 5,
          child: RawImage(image: image, fit: BoxFit.contain),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (_valid && !_busy && image != null) {
      return _photo(image);
    }
    return AlertDialog(
      scrollable: true,
      title: const Text('Dark Message'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_valid)
            Text(uiText("Просмотр заблокирован."))
          else if (_busy)
            const LinearProgressIndicator()
          else if (_text != null || _name != null) ...[
            if (_name != null)
              Text(_name!, style: Theme.of(context).textTheme.titleSmall),
            Text(_text ?? uiText("Для этого файла нет предпросмотра.")),
          ] else ...[
            if (_error)
              Text(uiText("Проверьте пароль и целостность сообщения.")),
            TextField(
              controller: _password,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _read(),
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(labelText: uiText("Пароль")),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(uiText("Закрыть")),
        ),
        if (_valid && !_busy && _text == null && _name == null)
          FilledButton(onPressed: _read, child: Text(uiText("Открыть"))),
        if (_valid && !_busy && _data != null)
          FilledButton(
            onPressed: _export,
            child: Text(
              _mediaType == null
                  ? uiText("Сохранить копию")
                  : uiText("Скачать"),
            ),
          ),
      ],
    );
  }
}
