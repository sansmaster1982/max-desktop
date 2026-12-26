import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Endian;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../../data/max/models/upload_input.dart';
import '../../l10n/strings.dart';

const _channel = MethodChannel('maxim/windows_attachments');
const _pixelLimit = 10000000;

/// Windows CF_DIB carries no BMP file header. Only import uncompressed,
/// true-colour data. Never use an embedded colour profile or a file reference.
Uint8List windowsDibToBmp(Uint8List dib) {
  if (dib.length < 40 || dib.length > 40 * 1024 * 1024) {
    throw const FormatException();
  }
  final info = ByteData.sublistView(dib);
  final header = info.getUint32(0, Endian.little);
  final width = info.getInt32(4, Endian.little);
  final height = info.getInt32(8, Endian.little).abs();
  final bits = info.getUint16(14, Endian.little);
  if (!const {40, 108, 124}.contains(header) ||
      width <= 0 ||
      height <= 0 ||
      width * height > _pixelLimit ||
      (bits != 24 && bits != 32) ||
      info.getUint16(12, Endian.little) != 1 ||
      info.getUint32(16, Endian.little) != 0 ||
      info.getUint32(32, Endian.little) != 0) {
    throw const FormatException();
  }
  final length = ((width * bits + 31) ~/ 32) * 4 * height;
  if (header + length > dib.length) throw const FormatException();
  final bmp = Uint8List(54 + length);
  bmp.setRange(14, 54, dib);
  final out = ByteData.sublistView(bmp);
  out.setUint16(0, 0x424d);
  out.setUint32(2, bmp.length, Endian.little);
  out.setUint32(10, 54, Endian.little);
  out.setUint32(14, 40, Endian.little);
  out.setUint32(34, length, Endian.little);
  bmp.setRange(54, bmp.length, dib, header);
  return bmp;
}

Future<ui.Image> _decode(List<dynamic> reply) async {
  final Uint8List bytes = reply[1] as Uint8List;
  final png = reply.first == true;
  if (png &&
      (bytes.length < 24 ||
          bytes.length > ClipboardImageInput.maxBytes ||
          ByteData.sublistView(bytes).getUint32(0) != 0x89504e47)) {
    throw const FormatException();
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(
    png ? bytes : windowsDibToBmp(bytes),
  );
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) {
      if (w <= 0 || h <= 0 || w * h > _pixelLimit) {
        throw const FormatException();
      }
      return const ui.TargetImageSize();
    },
  );
  try {
    if (codec.frameCount != 1) throw const FormatException();
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

class _Paste extends Action<PasteTextIntent> {
  _Paste(this.paste);
  final Future<void> Function(VoidCallback) paste;

  @override
  Object? invoke(PasteTextIntent intent) {
    final standard = callingAction;
    return paste(() => standard?.invoke(intent));
  }
}

final StreamController<List<dynamic>> _drops =
    StreamController<List<dynamic>>.broadcast(
      onListen: () {
        _channel.setMethodCallHandler((call) async {
          if (call.method == 'dropFiles' && call.arguments is List) {
            _drops.add(call.arguments as List);
          }
        });
        unawaited(
          _channel.invokeMethod<void>('acceptFiles', true).catchError((_) {}),
        );
      },
      onCancel: () {
        _channel.setMethodCallHandler(null);
        unawaited(
          _channel.invokeMethod<void>('acceptFiles', false).catchError((_) {}),
        );
      },
    );

Future<List<XFile>> checkedDropFiles(List<String> paths) async {
  if (paths.isEmpty || paths.length > 20) throw const FormatException();
  var total = 0;
  final files = <XFile>[];
  for (final path in paths) {
    if (!p.isAbsolute(path) ||
        p.split(path).contains('..') ||
        path.startsWith(r'\\') ||
        path.substring(2).contains(':') ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException();
    }
    final file = XFile(path);
    total += await file.length();
    if (total > 1024 * 1024 * 1024) throw const FormatException();
    files.add(file);
  }
  return files;
}

class WindowsChatAttachments extends StatefulWidget {
  const WindowsChatAttachments({
    super.key,
    required this.child,
    required this.enabled,
    required this.protected,
    required this.onFiles,
    required this.onPhoto,
  });
  final Widget child;
  final bool enabled;
  final bool protected;
  final Future<void> Function(List<XFile>) onFiles;
  final Future<void> Function(ClipboardImageInput) onPhoto;

  @override
  State<WindowsChatAttachments> createState() => _WindowsChatAttachmentsState();
}

class _WindowsChatAttachmentsState extends State<WindowsChatAttachments> {
  late final StreamSubscription<List<dynamic>> _subscription;
  bool _busy = false;
  bool get _current =>
      mounted && widget.enabled && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _subscription = _drops.stream.listen(_drop);
  }

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }

  void _error() {
    if (!_current) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          uiText("Не удалось открыть выбранные файлы. Попробуйте ещё раз."),
        ),
      ),
    );
  }

  Future<void> _drop(List<dynamic> event) async {
    if (!_current || _busy || event.length < 3) return;
    final box = Scaffold.of(context).context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final point =
        Offset((event[0] as num).toDouble(), (event[1] as num).toDouble()) /
        View.of(context).devicePixelRatio;
    if (!box.size.contains(box.globalToLocal(point))) return;
    _busy = true;
    try {
      final files = await checkedDropFiles(
        event.skip(2).cast<String>().toList(),
      );
      if (_current) await widget.onFiles(files);
    } catch (_) {
      _error();
    } finally {
      _busy = false;
    }
  }

  Future<void> _paste(VoidCallback textPaste) async {
    if (!_current || _busy) return textPaste();
    final protected = widget.protected;
    _busy = true;
    ui.Image? image;
    Uint8List? bytes;
    try {
      final reply = await _channel.invokeListMethod<dynamic>('pasteImage');
      if (!_current || widget.protected != protected) return;
      if (reply == null) return textPaste();
      final preview = image = await _decode(reply);
      if (!mounted || !_current || widget.protected != protected) return;
      final dialog = DialogRoute<bool>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              content: SizedBox(
                width: 520,
                height: 350,
                child: RawImage(image: preview, fit: BoxFit.contain),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(uiText("Отмена")),
                ),
                FilledButton.icon(
                  icon: Icon(protected ? Icons.lock : Icons.send),
                  label: Text(
                    protected
                        ? uiText("Зашифровать и отправить")
                        : uiText("Отправить (1)"),
                  ),
                  onPressed: () => Navigator.pop(dialog, true),
                ),
              ],
            ),
      );
      final confirmed = await Navigator.of(context).push(dialog);
      await dialog.completed;
      if (confirmed != true || !_current || widget.protected != protected) {
        return;
      }
      final encoded = await preview.toByteData(format: ui.ImageByteFormat.png);
      if (encoded == null ||
          encoded.lengthInBytes > ClipboardImageInput.maxBytes) {
        throw const FormatException();
      }
      bytes = encoded.buffer.asUint8List(
        encoded.offsetInBytes,
        encoded.lengthInBytes,
      );
      if (_current && widget.protected == protected) {
        await widget.onPhoto(ClipboardImageInput(bytes, protected: protected));
      }
    } on MissingPluginException {
      if (_current) textPaste();
    } catch (_) {
      _error();
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
      image?.dispose();
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) =>
      Actions(actions: {PasteTextIntent: _Paste(_paste)}, child: widget.child);
}
