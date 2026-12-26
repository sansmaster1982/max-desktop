import 'dart:async';
import 'dart:ui' show Size;

import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class FakeVoicePlayer extends VideoPlayerPlatform {
  FakeVoicePlayer({this.duration = const Duration(seconds: 1)});
  final Duration duration;
  final events = <int, StreamController<VideoEvent>>{};
  final sources = <String>[];
  final playing = <int>{};
  final starts = <int>[];
  final disposed = <int>[];
  var overlap = false;
  @override
  Future<void> init() async {}
  @override
  Future<int> create(DataSource source) async {
    final uri = Uri.parse(source.uri!);
    if (source.sourceType != DataSourceType.file || !uri.isScheme('file')) {
      throw StateError('Only local files are allowed');
    }
    sources.add(p.basename(uri.toFilePath()));
    return sources.length;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final stream = events[playerId] = StreamController<VideoEvent>();
    stream.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: Size.zero,
      ),
    );
    return stream.stream;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(milliseconds: 250);
  @override
  Future<void> play(int playerId) async {
    starts.add(playerId);
    playing.add(playerId);
    overlap |= playing.length > 1;
  }

  @override
  Future<void> pause(int playerId) async {
    playing.remove(playerId);
  }

  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    playing.remove(playerId);
    await events.remove(playerId)?.close();
  }
}
