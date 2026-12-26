import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_attachment_view.dart';
import 'package:maxim_messenger/ui/demo/demo_chat.dart';
import 'package:maxim_messenger/ui/demo/demo_profile.dart';
import 'package:maxim_messenger/ui/widgets/voice_recorder_panel.dart';
// Exercise the installed plugin interfaces without a microphone or playback.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record/record.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Mic extends Fake implements AudioRecorder {
  bool started = false;
  bool cancelled = false;
  bool released = false;
  final _chunks = StreamController<Uint8List>();

  @override
  Future<bool> hasPermission() async => true;

  @override
  Stream<RecordState> onStateChanged() => const Stream.empty();

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    started = true;
    _chunks.add(Uint8List.fromList([1, 2, 3]));
    return _chunks.stream;
  }

  @override
  Future<Amplitude> getAmplitude() async => Amplitude(current: -18, max: -3);

  @override
  Future<String?> stop() async {
    await _chunks.close();
    return null;
  }

  @override
  Future<void> cancel() async => cancelled = true;

  @override
  Future<void> dispose() async {
    released = true;
    if (!_chunks.isClosed) await _chunks.close();
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;

  @override
  Future<String> getTemporaryPath() async => root.path;
}

class _Player extends VideoPlayerPlatform {
  bool playing = false;
  bool disposed = false;
  File? file;

  @override
  Future<void> init() async {}

  @override
  Future<int> create(DataSource source) async {
    final uri = Uri.parse(source.uri!);
    if (source.sourceType != DataSourceType.file || !uri.isScheme('file')) {
      throw StateError('Expected only a local clip');
    }
    file = File(uri.toFilePath());
    return 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 2),
      size: Size.zero,
    ),
  );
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
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<void> dispose(int playerId) async {
    disposed = true;
    playing = false;
  }
}

void main() {
  Future<void> start(WidgetTester t, DemoProfile profile, _Mic mic) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(
        home: DemoChatScreen(
          profile: profile,
          chat: profile.chats.first,
          createRecorder: () => mic,
        ),
      ),
    );
    expect(mic.started, isFalse);
    await t.tap(find.byKey(const Key('demoMic')));
    await t.pump();
    await t.pump();
    expect(mic.started, isTrue);
    await t.pump(const Duration(seconds: 2));
    expect(find.byType(VoiceRecorderPanel), findsOneWidget);
    expect(find.text('00:02'), findsOneWidget);
  }

  testWidgets('Cancelling a recording releases the mic and sends nothing', (
    t,
  ) async {
    final profile = DemoProfile();
    addTearDown(profile.dispose);
    final count = profile.chats.first.messages.length;
    final mic = _Mic();
    await start(t, profile, mic);
    await t.tap(find.byTooltip('Удалить запись'));
    await t.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(profile.chats.first.messages.length, count);
    expect(find.byKey(const Key('demoMic')), findsOneWidget);
  });

  testWidgets(
    'A sent recording plays only on tap and releases the temporary file',
    (t) async {
      final root = Directory.systemTemp.createTempSync('demo-voice-test-');
      final paths = PathProviderPlatform.instance;
      final player = VideoPlayerPlatform.instance;
      final fake = _Player();
      PathProviderPlatform.instance = _Paths(root);
      VideoPlayerPlatform.instance = fake;
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        VideoPlayerPlatform.instance = player;
        root.deleteSync();
      });
      Future<void> waitFor(bool Function() ready) async {
        for (int i = 0; i < 100 && !ready(); i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      final profile = DemoProfile();
      final chat = profile.chats.first;
      final mic = _Mic();
      await start(t, profile, mic);
      await t.tap(find.byTooltip('Отправить голосовое'));
      await t.pumpAndSettle();
      expect(mic.released, isTrue);
      final clip = profile.attachmentFor(chat.messages.last)!;
      expect(clip.isVoice, isTrue);
      expect(clip.voiceMs, 2000);
      expect(clip.bytes, [1, 2, 3]);
      expect(fake.file, isNull);
      expect(root.listSync(), isEmpty);
      await t.tap(find.byType(DemoAttachmentBubble));
      await waitFor(() => fake.playing);
      await t.pump(const Duration(milliseconds: 400));
      expect(fake.file!.readAsBytesSync(), [1, 2, 3]);
      await t.tap(find.byTooltip('Пауза'));
      await t.pump();
      expect(fake.playing, isFalse);
      await t.tap(find.byTooltip('Воспроизвести аудио'));
      await t.pump();
      expect(fake.playing, isTrue);
      await t.tap(find.byKey(const Key('demoPreviewClose')));
      await t.pump(const Duration(milliseconds: 500));
      await waitFor(() => fake.disposed && root.listSync().isEmpty);
      expect(fake.playing, isFalse);
      await t.pumpWidget(const SizedBox.shrink());
      profile.dispose();
      expect(clip.bytes, everyElement(0));
    },
  );
}
