import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/max/models/chat.dart';
import '../../l10n/strings.dart';
import '../../state/chats_controller.dart';
import '../../state/dark_chat.dart';
import '../../state/providers.dart';
import '../widgets/attach_picker.dart';
import '../widgets/dark_chat_bar.dart';
import 'chat_screen.dart';
import 'forward_picker_screen.dart';

const incomingShareChannel = MethodChannel('maxim/incoming_share');

/// Mobile hosts deliver private copies. Windows shares are original files
/// selected in Explorer. Never remove originals or paths retained by the outbox.
class IncomingBatch {
  IncomingBatch._(this.files, this.text, this._owned);

  final List<XFile> files;
  final String? text;
  final Set<String> _owned;

  static Future<IncomingBatch> parse(
    List<dynamic> items, {
    Directory? temp,
  }) async {
    if (items.isEmpty || items.length > 10) throw const FormatException();
    final first = items.first as Map;
    if (items.length == 1 && first['text'] is String) {
      final text = first['text'] as String;
      if (text.trim().isEmpty || text.length > 4000) {
        throw const FormatException();
      }
      return IncomingBatch._([], text, {});
    }
    final files = <XFile>[];
    final owned = <String>{};
    final root = temp == null ? null : p.join(temp.path, 'incoming_share');
    var total = 0;
    for (final item in items.cast<Map>()) {
      final path = item['path'] as String;
      if (!p.isAbsolute(path) || path != p.normalize(path)) {
        throw const FormatException();
      }
      if (root != null) {
        if (!p.isWithin(root, path)) throw const FormatException();
        final parts = p.split(p.relative(path, from: root));
        if (parts.length != 3 || !RegExp(r'^[0-9]+$').hasMatch(parts[1])) {
          throw const FormatException();
        }
        var component = root;
        for (final part in ['', ...parts]) {
          if (part.isNotEmpty) component = p.join(component, part);
          if (await FileSystemEntity.isLink(component)) {
            throw const FormatException();
          }
        }
      }
      final file = File(path);
      final stat = await file.stat();
      total += stat.size;
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          total > 1024 * 1024 * 1024) {
        throw const FormatException();
      }
      if (root != null) owned.add(path);
      files.add(XFile(path, mimeType: item['mime'] as String?));
    }
    return IncomingBatch._(files, null, owned);
  }

  Future<void> release() async {
    for (final path in _owned) {
      try {
        final file = File(path);
        await file.delete();
        // Non-recursive, so that other attachments can still be retried.
        await file.parent.delete();
        await file.parent.parent.delete();
      } on FileSystemException {
        // Parent still in use, or the OS already evicted the cache entry.
      }
    }
  }

  Future<bool> send(
    BuildContext context,
    WidgetRef ref,
    MaxChat chat,
    String name,
  ) async {
    final owner = ref.read(maxClientProvider).myProfileId;
    final dark = ref.read(darkChatProvider(chat.id));
    await dark.ready;
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    if (!dark.writable) {
      await showDialog<void>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              title: Text(name),
              content: ListenableBuilder(
                listenable: dark,
                builder:
                    (_, __) => DarkChatBar(
                      dark: dark,
                      chat: chat,
                      retry: () {
                        ref.invalidate(darkChatProvider(chat.id));
                        Navigator.pop(dialog);
                      },
                    ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(uiText("Готово")),
                ),
              ],
            ),
      );
      if (!context.mounted || !dark.writable) return false;
    }
    final revision = dark.revision;
    final protected = dark.enabled;
    void check() {
      if (!context.mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          owner == null ||
          owner <= 0 ||
          ref.read(maxClientProvider).myProfileId != owner ||
          !dark.current(revision) ||
          !dark.writable) {
        throw DarkChatError(
          uiText("Настройки чата изменились. Повторите действие."),
        );
      }
    }

    check();
    final body = text;
    if (body != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              scrollable: true,
              title: Text(name),
              content: Text(body),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(uiText("Отмена")),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(
                    protected
                        ? uiText("Зашифровать и отправить")
                        : uiText("Отправить"),
                  ),
                ),
              ],
            ),
      );
      if (ok != true) return false;
      check();
      await ref
          .read(chatHistoryProvider(chat.id).notifier)
          .send(body, revision: revision);
    } else {
      final selected = await AttachPicker.show(
        context,
        protected: protected,
        dropped: files,
        recipient: name,
      );
      if (selected.isEmpty) return false;
      check();
      // Once handed to sendMedia a plain attachment can be the only local
      // copy used by a retry, even when the sending view gets disposed.
      if (!protected) _owned.removeAll(selected.map((f) => f.path));
      await ref
          .read(chatHistoryProvider(chat.id).notifier)
          .sendMedia(selected, revision: revision);
    }
    return true;
  }
}

/// Installed only in the authenticated shell. Cold starts, new intents and
/// resume notifications all drain one batch at a time, with no automatic send.
class IncomingShareHost extends StatefulWidget {
  const IncomingShareHost({super.key, required this.child});
  final Widget child;
  @override
  State<IncomingShareHost> createState() => _IncomingShareHostState();
}

class _IncomingShareHostState extends State<IncomingShareHost> {
  late final AppLifecycleListener _lifecycle;
  bool _running = false;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _request);
    incomingShareChannel.setMethodCallHandler((call) async {
      if (call.method == 'pending') _request();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _request());
  }

  void _request() {
    if (!mounted) return;
    _pending = true;
    if (!_running) unawaited(_drain());
  }

  Future<void> _drain() async {
    _running = true;
    try {
      while (mounted && _pending) {
        _pending = false;
        IncomingBatch? batch;
        try {
          final raw = await incomingShareChannel.invokeListMethod<dynamic>(
            'takePending',
          );
          if (raw == null || raw.isEmpty) continue;
          _pending = true;
          batch = await IncomingBatch.parse(
            raw,
            temp: Platform.isWindows ? null : await getTemporaryDirectory(),
          );
          if (!mounted) break;
          final send = batch.send;
          final navigator = Navigator.of(context, rootNavigator: true);
          final target = await navigator.push<MaxChat>(
            MaterialPageRoute(
              builder: (_) => ForwardPickerScreen.share(onShare: send),
            ),
          );
          // A completed send can still be queued offline or rejected. Show
          // the actual delivery state from the recipient's history.
          if (mounted && target != null) {
            unawaited(
              navigator.push<void>(
                MaterialPageRoute(
                  builder:
                      (_) => ChatScreen(chatId: target.id, title: target.title),
                ),
              ),
            );
          }
        } on MissingPluginException {
          return;
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  uiText(
                    "Не удалось открыть выбранные файлы. Попробуйте ещё раз.",
                  ),
                ),
              ),
            );
          }
        } finally {
          await batch?.release();
        }
      }
    } finally {
      _running = false;
    }
  }

  @override
  void dispose() {
    incomingShareChannel.setMethodCallHandler(null);
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
