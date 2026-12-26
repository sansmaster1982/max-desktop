import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../../l10n/strings.dart';
import 'demo_attachment.dart';

String demoDuration(Duration duration) =>
    "${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}";

/// Mounted only after tapping a recorded voice message. No picked file is
/// passed to the player. The platform needs a file for this short-lived copy.
class DemoVoicePlayer extends StatefulWidget {
  const DemoVoicePlayer({super.key, required this.clip});
  final DemoAttachment clip;

  @override
  State<DemoVoicePlayer> createState() => _DemoVoicePlayerState();
}

class _DemoVoicePlayerState extends State<DemoVoicePlayer> {
  late final AppLifecycleListener _lifecycle;
  VideoPlayerController? _player;
  Directory? _folder;
  bool _closed = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        if (!_closed) setState(_close);
      },
    );
    unawaited(_open());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _close();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _close();
    super.dispose();
  }

  void _close() {
    _closed = true;
    unawaited(_release(_player, _folder));
    _player = null;
    _folder = null;
  }

  static Future<void> _release(
    VideoPlayerController? player,
    Directory? folder,
  ) async {
    try {
      await player?.dispose().timeout(const Duration(seconds: 3));
    } catch (_) {
      // The platform may have already released the player.
    }
    if (folder == null) return;
    try {
      final file = File(p.join(folder.path, 'clip.aac'));
      if (await file.exists()) await file.delete();
      await folder.delete();
    } on FileSystemException {
      // The app's temporary directory can be reclaimed by the OS.
    }
  }

  Future<void> _open() async {
    Directory? folder;
    VideoPlayerController? player;
    try {
      if (!widget.clip.isVoice) throw const FormatException();
      final cache = await getTemporaryDirectory();
      if (_closed) return;
      folder = await cache.createTemp('maxim-practice-');
      if (_closed) return;
      final source = File(p.join(folder.path, 'clip.aac'));
      await source.writeAsBytes(widget.clip.bytes);
      if (_closed) return;
      player = VideoPlayerController.file(source);
      await player.initialize().timeout(const Duration(seconds: 8));
      if (_closed) return;
      setState(() {
        _player = player;
        _folder = folder;
      });
      // The widget now owns the resources and releases them on dismissal.
      player = null;
      folder = null;
      await _toggle();
    } catch (_) {
      if (!_closed) setState(() => _failed = true);
    } finally {
      await _release(player, folder);
    }
  }

  Future<void> _toggle() async {
    final player = _player;
    if (player == null || _closed) return;
    try {
      if (player.value.isPlaying) {
        await player.pause();
      } else if (WidgetsBinding.instance.lifecycleState ==
          AppLifecycleState.resumed) {
        await player.play();
      }
    } catch (_) {
      if (!_closed) {
        setState(() {
          _failed = true;
          _close();
        });
      }
    }
  }

  Widget _error() =>
      Text(uiText('Плеер не смог воспроизвести запись. Попробуйте ещё раз.'));

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (_failed) return _error();
    if (_closed) return Text(uiText('Пауза'));
    if (player == null) return const LinearProgressIndicator();
    return ValueListenableBuilder(
      valueListenable: player,
      builder: (_, value, _) {
        if (value.hasError) return _error();
        final length = value.duration.inMilliseconds;
        final progress =
            value.position.inMilliseconds / (length > 0 ? length : 1);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: progress.clamp(0.0, 1.0)),
            const SizedBox(height: 8),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                IconButton.filled(
                  tooltip:
                      value.isPlaying
                          ? uiText('Пауза')
                          : uiText('Воспроизвести аудио'),
                  onPressed: _toggle,
                  icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
                ),
                Text(
                  '${demoDuration(value.position)} / ${demoDuration(value.duration)}',
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
