import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:maxim_messenger/core/local_playback.dart';
import 'package:path/path.dart' as p;
// Exercise the installed plugins via their test interfaces, without real devices.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'fixtures/fake_voice_player.dart';

class _Owner extends Fake implements MaxClient {
  @override
  int get myProfileId => 7;
}

class _PendingVideo extends FakeVoicePlayer {
  final ready = Completer<void>();

  @override
  Future<int> create(DataSource source) async {
    final id = await super.create(source);
    await ready.future;
    return id;
  }

  @override
  Widget buildView(int playerId) => const SizedBox();
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String> getTemporaryPath() async => root.path;
  @override
  Future<String> getApplicationSupportPath() async => root.path;
}

// The first frame reproduces the Samsung 44.1 kHz mono configuration
// accidentally wrapped in ADTS by record_android. Only the next two frames
// are samples. FFmpeg exercises real decoding in voice_container_test.
Uint8List _adts() => Uint8List.fromList([
  0xff,
  0xf9,
  0x50,
  0x40,
  1,
  0x3f,
  0xfc,
  0x12,
  0x08,
  for (var i = 0; i < 2; i++) ...[
    0xff,
    0xf9,
    0x50,
    0x40,
    1,
    0x7f,
    0xfc,
    1,
    2,
    3,
    4 + i,
  ],
]);

void _expectPlaybackCopy(Directory root) {
  final file = root
      .listSync(recursive: true)
      .whereType<File>()
      .singleWhere((f) => p.basename(f.path) == 'audio.m4a');
  final bytes = file.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  expect(String.fromCharCodes(bytes, 4, 12), 'ftypM4A ');
  final mdat = data.getUint32(0);
  expect(String.fromCharCodes(bytes, mdat + 4, mdat + 8), 'mdat');
  expect(bytes.sublist(mdat + 8, mdat + data.getUint32(mdat)), [
    1,
    2,
    3,
    4,
    1,
    2,
    3,
    5,
  ]);
}

// One second of mono PCM.
Uint8List _wave() {
  final data = ByteData(44 + 8000);
  final bytes = data.buffer.asUint8List();
  bytes.setAll(0, 'RIFF'.codeUnits);
  data.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setAll(8, 'WAVEfmt '.codeUnits);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 8000, Endian.little);
  data.setUint32(28, 8000, Endian.little);
  data.setUint16(32, 1, Endian.little);
  data.setUint16(34, 8, Endian.little);
  bytes.setAll(36, 'data'.codeUnits);
  data.setUint32(40, 8000, Endian.little);
  bytes.fillRange(44, bytes.length, 128);
  return bytes;
}

void main() {
  testWidgets('A delayed video stays silent behind the lock and after unlock', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('maxim-video-lock-test-');
    final paths = PathProviderPlatform.instance;
    final player = VideoPlayerPlatform.instance;
    final fake = _PendingVideo();
    final visible = ValueNotifier(true);
    PathProviderPlatform.instance = _Paths(root);
    VideoPlayerPlatform.instance = fake;
    addTearDown(() {
      visible.dispose();
      PathProviderPlatform.instance = paths;
      VideoPlayerPlatform.instance = player;
      root.deleteSync(recursive: true);
    });
    final source = File(p.join(root.path, 'clip.mp4'))
      ..writeAsBytesSync('0000ftypisom'.codeUnits);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [maxClientProvider.overrideWithValue(_Owner())],
        child: MaterialApp(
          builder:
              (_, child) => ValueListenableBuilder(
                valueListenable: visible,
                builder:
                    (_, show, _) => TickerMode(enabled: show, child: child!),
              ),
          home: const Scaffold(body: Text('Chat')),
        ),
      ),
    );
    MediaPlayerScreen.open(
      tester.element(find.text('Chat')),
      MaxAttach(type: MaxAttachType.video, localPath: source.path),
      17,
      5,
    );
    // File access and releasing the decoder complete on the real I/O loop.
    Future<void> waitForPlatform(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    await tester.pump();
    await waitForPlatform(() => fake.sources.isNotEmpty);
    expect(fake.sources, ['clip.mp4']);
    visible.value = false;
    await tester.pump();
    fake.ready.complete();
    await tester.pump();
    expect(fake.starts, isEmpty);
    visible.value = true;
    await tester.pumpAndSettle();
    expect(fake.starts, isEmpty);
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pump();
    expect(fake.starts, [1]);
    await tester.pumpWidget(const SizedBox.shrink());
    await waitForPlatform(() => fake.disposed.isNotEmpty);
    expect(fake.disposed, [1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Protected voice never plays the envelope, and temporary audio is cleared on background',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('maxim-voice-test-');
      final paths = PathProviderPlatform.instance;
      final player = VideoPlayerPlatform.instance;
      // Android reports ExoPlayer TIME_UNSET for some ADTS streams.
      // The plugin turns the millisecond sentinel into a tiny Dart duration.
      final fake = FakeVoicePlayer(
        duration: switch (defaultTargetPlatform) {
          TargetPlatform.android => Duration(
            milliseconds: int.parse('-9223372036854775807'),
          ),
          TargetPlatform.iOS => Duration.zero,
          _ => const Duration(seconds: 1),
        },
      );
      PathProviderPlatform.instance = _Paths(root);
      VideoPlayerPlatform.instance = fake;
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        VideoPlayerPlatform.instance = player;
        root.deleteSync(recursive: true);
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var reads = 0;
      final decrypted = _adts();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(_Owner()),
            voicePlaybackProvider.overrideWithValue(LocalPlayback.standard),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 220,
                child: InlineVoicePlayer(
                  attach: const MaxAttach(
                    type: MaxAttachType.file,
                    fileName: 'DM-0.darkm',
                    downloadUrl: 'https://a.oneme.ru/upload/DM-0.darkm',
                  ),
                  chatId: 17,
                  messageId: 18,
                  privateVoice: () async {
                    reads++;
                    if (reads == 1) return (name: 'voice.aac', data: decrypted);
                    return (name: 'voice.wav', data: _wave());
                  },
                ),
              ),
            ),
          ),
        ),
      );
      expect(reads, 0);
      expect(root.listSync(), isEmpty);
      await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести аудио')));
      await tester.pump();
      Future<void> waitUntil(bool Function() ready) async {
        for (var i = 0; i < 100 && !ready(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      await waitUntil(() => fake.playing.isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(fake.playing, {
        1,
      }, reason: 'Unexpected stop at duration ${fake.duration}');
      expect(find.bySemanticsLabel(RegExp('Пауза')), findsOneWidget);
      expect(reads, 1);
      expect(fake.sources, ['audio.m4a']);
      _expectPlaybackCopy(root);
      expect(decrypted, _adts());
      expect(find.byTooltip('Сохранить копию'), findsNothing);
      expect(root.listSync(), hasLength(1));
      await tester.tap(find.bySemanticsLabel(RegExp('Пауза')));
      await tester.pump();
      expect(fake.disposed, isEmpty);
      await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести аудио')));
      await tester.pump();
      expect(fake.playing, {1});
      fake.events[1]!.addError(
        PlatformException(code: 'decoder', message: 'unsafe /path'),
      );
      await tester.pump();
      await waitUntil(() => fake.playing.isEmpty && root.listSync().isEmpty);
      expect(find.textContaining('unsafe'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Повторить')), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(RegExp('Повторить')));
      await tester.pump();
      await waitUntil(() => fake.playing.contains(2));
      expect(fake.sources.last, 'audio.wav');
      fake.events[2]!.add(VideoEvent(eventType: VideoEventType.completed));
      await tester.pump();
      await waitUntil(() => fake.playing.isEmpty && root.listSync().isEmpty);
      expect(
        find.bySemanticsLabel(RegExp('Воспроизвести аудио')),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel(RegExp('Воспроизвести аудио')));
      await tester.pump();
      await waitUntil(() => fake.playing.contains(3));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await waitUntil(() => fake.playing.isEmpty && root.listSync().isEmpty);
      expect(fake.disposed, [1, 2, 3]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(fake.playing, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'inline voice pauses, switches exclusively and stays silent after leaving',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('maxim-inline-');
      final paths = PathProviderPlatform.instance;
      final player = VideoPlayerPlatform.instance;
      final fake = FakeVoicePlayer();
      PathProviderPlatform.instance = _Paths(root);
      VideoPlayerPlatform.instance = fake;
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        VideoPlayerPlatform.instance = player;
        root.deleteSync(recursive: true);
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final navigator = GlobalKey<NavigatorState>();
      Widget recording(int n) {
        final file = File(p.join(root.path, n == 2 ? 'clip2.aac' : 'clip1.wav'))
          ..writeAsBytesSync(n == 2 ? _adts() : _wave());
        return InlineVoicePlayer(
          key: ValueKey(n),
          chatId: 17,
          messageId: n,
          attach: MaxAttach(
            type: MaxAttachType.audio,
            localPath: file.path,
            fileId: n,
            durationMs: 1000,
            status: MaxAttachStatus.downloaded,
          ),
        );
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(_Owner()),
            voicePlaybackProvider.overrideWithValue(LocalPlayback.standard),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            home: Scaffold(
              body: SizedBox(
                width: 230,
                child: Column(children: [recording(1), recording(2)]),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(fake.sources, isEmpty);
      final play = find.bySemanticsLabel(RegExp('Воспроизвести аудио'));
      final pause = find.bySemanticsLabel(RegExp('Пауза'));
      expect(play, findsNWidgets(2));

      Future<void> start(Finder button, int id) async {
        await tester.tap(button);
        await tester.pump();
        // File.exists and resolveSymbolicLinks complete on the real I/O loop.
        for (var i = 0; i < 80 && !fake.playing.contains(id); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        await tester.pump();
        expect(
          fake.playing,
          {id},
          reason:
              'Opened ${fake.sources}, lifecycle ${tester.binding.lifecycleState}, rows ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data)}',
        );
        expect(pause, findsOneWidget);
      }

      // The controller is initialized after asynchronous file access. Its
      // disposal future can therefore complete outside the fake timer zone.
      Future<void> drainPlatform() async {
        // The staged M4A remains locked until the decoder releases it.
        bool cleaned() => root.listSync().whereType<Directory>().isEmpty;
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (cleaned()) break;
        }
        expect(cleaned(), isTrue);
        await tester.pump();
      }

      await start(play.first, 1);
      await tester.tap(pause);
      await tester.pump();
      expect(fake.playing, isEmpty);
      expect(play, findsNWidgets(2));
      await start(play.first, 1);
      expect(fake.sources, ['clip1.wav']);
      await start(play, 2);
      expect(fake.sources, ['clip1.wav', 'audio.m4a']);
      _expectPlaybackCopy(root);
      expect(File(p.join(root.path, 'clip2.aac')).readAsBytesSync(), _adts());
      expect(fake.disposed, [1]);
      expect(fake.overlap, isFalse);

      unawaited(
        navigator.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Следующий экран')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Следующий экран'), findsOneWidget);
      await drainPlatform();
      expect(
        fake.playing,
        isEmpty,
        reason:
            'Released ${fake.disposed}, active ${fake.starts}, hidden chat ${tester.widgetList<Text>(find.byType(Text, skipOffstage: false)).map((t) => t.data)}',
      );
      expect(fake.disposed, [1, 2]);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(play, findsNWidgets(2));
      expect(fake.starts, [1, 1, 2]);

      await start(play.last, 3);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await drainPlatform();
      expect(fake.playing, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await drainPlatform();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await drainPlatform();
      await tester.pumpAndSettle();
      expect(fake.disposed, [1, 2, 3]);
      expect(fake.playing, isEmpty);
      expect(fake.starts, [1, 1, 2, 3]);
      expect(play, findsNWidgets(2));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );
}
