import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart';

/// Playback of an already validated, local file. No attachment URL or chat
/// credential is passed to either native backend.
abstract class LocalPlayback {
  factory LocalPlayback.standard(File file) = _StandardPlayback;
  factory LocalPlayback.windowsAudio(File file) = _WindowsAudio;

  ValueListenable<VideoPlayerValue> get state;
  Future<void> initialize();
  Future<void> play();
  Future<void> pause();
  Future<void> dispose();
  VideoPlayerController? get video;
}

class _StandardPlayback implements LocalPlayback {
  _StandardPlayback(File file) : video = VideoPlayerController.file(file);

  @override
  final VideoPlayerController video;
  @override
  ValueListenable<VideoPlayerValue> get state => video;
  @override
  Future<void> initialize() => video.initialize();
  @override
  Future<void> play() => video.play();
  @override
  Future<void> pause() => video.pause();
  @override
  Future<void> dispose() => video.dispose();
}

/// Audio-only streams have no video frames. Starting a VideoController for
/// these files can leave Windows waiting for video initialization at 0:00.
class _WindowsAudio implements LocalPlayback {
  _WindowsAudio(this.file);

  final File file;
  final _player = Player(
    configuration: const PlayerConfiguration(protocolWhitelist: ['file']),
  );
  final _listeners = <StreamSubscription<dynamic>>[];
  bool _disposed = false;

  @override
  VideoPlayerController? get video => null;
  @override
  final ValueNotifier<VideoPlayerValue> state = ValueNotifier(
    const VideoPlayerValue(duration: Duration.zero),
  );

  @override
  Future<void> initialize() async {
    final events = _player.stream;
    _listeners.addAll([
      events.error.listen((_) {
        if (!_disposed) state.value = VideoPlayerValue.erroneous('audio');
      }),
      events.duration.listen((d) => _update(duration: d)),
      events.position.listen((p) => _update(position: p)),
      events.playing.listen((playing) => _update(playing: playing)),
      events.completed.listen((done) => _update(completed: done)),
    ]);
    await _player.open(Media(file.absolute.uri.toString()), play: false);
    if (_disposed) return;
    if (state.value.hasError) throw const FormatException();
    state.value = state.value.copyWith(isInitialized: true);
  }

  void _update({
    Duration? duration,
    Duration? position,
    bool? playing,
    bool? completed,
  }) {
    if (_disposed || state.value.hasError) return;
    final current = state.value;
    state.value = current.copyWith(
      duration: duration,
      position: completed == true ? current.duration : position,
      isPlaying: completed == true ? false : playing,
      isCompleted: completed,
    );
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await Future.wait(_listeners.map((s) => s.cancel()));
    } finally {
      state.dispose();
      await _player.dispose();
    }
  }
}
