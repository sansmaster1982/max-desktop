import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/private_media.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/photo_view_screen.dart';
import 'package:maxim_messenger/ui/widgets/attach_preview.dart';
import 'package:maxim_messenger/ui/widgets/attachment_save.dart';
import 'package:maxim_messenger/ui/widgets/dark_reader.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:maxim_messenger/core/local_playback.dart';
import 'package:path/path.dart' as p;
// Exercise the installed plugin's platform interface without accessing a device.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'fixtures/fake_voice_player.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String> getTemporaryPath() async => root.path;
  @override
  Future<String> getApplicationSupportPath() async => root.path;
}

class _Session extends Fake implements MaxClient {
  @override
  int get myProfileId => 17;
}

class _Chat extends ChangeNotifier implements DarkChat {
  @override
  final revision = Object();
  @override
  bool unlocked = true;
  @override
  bool get writable => unlocked;
  @override
  bool current(Object revision) => this.revision == revision;
  int? duration;
  @override
  int? voiceDuration(String? name) => duration;
  int reads = 0;
  Completer<void>? hold;
  @override
  Future<RevealedFile> openFile(
    String path,
    Object revision, {
    String? password,
  }) async {
    reads++;
    await hold?.future;
    return (
      name: 'voice.wav',
      data: Uint8List.fromList('RIFF....WAVE'.codeUnits),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _io(WidgetTester tester, bool Function() finished) async {
  for (var i = 0; i < 100 && !finished(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(finished(), isTrue);
}

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  const channel = MethodChannel('maxim/attachment_export');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory root;
  late File original;
  late List<MethodCall> calls;
  late PathProviderPlatform oldPaths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('maxim-test-export-');
    original = File(p.join(root.path, 'document.pdf'))
      ..writeAsBytesSync([1, 2, 3]);
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root);
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return false;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    PathProviderPlatform.instance = oldPaths;
    root.deleteSync(recursive: true);
  });

  Widget chat(Widget body) => ProviderScope(
    overrides: [
      maxClientProvider.overrideWithValue(_Session()),
      voicePlaybackProvider.overrideWithValue(LocalPlayback.standard),
    ],
    child: MaterialApp(home: Scaffold(body: SizedBox(width: 220, child: body))),
  );

  test(
    'Crash recovery removes only marked private player directories',
    () async {
      final abandoned = Directory(
        p.join(root.path, 'maxim-private-${'a' * 36}'),
      )..createSync();
      final unrelated = Directory(
        p.join(root.path, 'maxim-private-${'b' * 36}'),
      )..createSync();
      File(p.join(abandoned.path, '.maxim-lock')).createSync();
      File(p.join(abandoned.path, 'audio.aac')).writeAsStringSync('dummy');
      await clearPrivateMediaCache(cache: root);
      expect(abandoned.existsSync(), isFalse);
      expect(unrelated.existsSync(), isTrue);
      expect(original.existsSync(), isTrue);
    },
  );

  testWidgets(
    'Cancelling export never overwrites an existing file or retains the staged copy',
    (tester) async {
      var sawBytes = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        final source = File((call.arguments as Map)['path'] as String);
        sawBytes = source.readAsBytesSync().single == 5;
        return false;
      });
      final saved = await tester.runAsync(
        () => saveAttachment(
          name: '../document.pdf',
          bytes: Uint8List.fromList([5]),
          current: () => true,
        ),
      );
      expect(saved, isFalse);
      expect(sawBytes, isTrue);
      expect(calls.single.method, 'save');
      expect((calls.single.arguments as Map)['name'], 'document.pdf');
      expect(original.readAsBytesSync(), [1, 2, 3]);
      expect(root.listSync(), hasLength(1));
      expect(
        await saveAttachment(
          name: 'ignored',
          source: original,
          current: () => false,
        ),
        isFalse,
      );
      expect(calls, hasLength(1));
    },
    variant: platforms,
  );

  const actions = MethodChannel('maxim/attachment_actions');

  testWidgets(
    'Android opens a document separately from saving it',
    (tester) async {
      final attempts = <MethodCall>[];
      messenger.setMockMethodCallHandler(actions, (call) async {
        attempts.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(actions, null));
      await tester.pumpWidget(
        chat(
          AttachPreview(
            attach: MaxAttach(
              type: MaxAttachType.file,
              fileName: 'paper.pdf',
              localPath: original.path,
            ),
            chatId: 1,
            messageServerId: 9,
          ),
        ),
      );
      await tester.tap(find.text('paper.pdf'));
      await _io(
        tester,
        () =>
            attempts.isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      expect(attempts.single.method, 'openDocument');
      expect((attempts.single.arguments as Map)['mimeType'], 'application/pdf');
      expect(calls, isEmpty);
      await tester.tap(find.byTooltip('Сохранить копию'));
      await _io(tester, () => calls.isNotEmpty);
      expect(calls.single.method, 'save');
      expect(attempts, hasLength(1));
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  for (final all in [false, true]) {
    testWidgets(
      'Photo sent as FILE opens with zoom and saves ${all ? "album" : "selection"} without .darkm or documents',
      (tester) async {
        final gallery = <MethodCall>[];
        messenger.setMockMethodCallHandler(actions, (call) async {
          gallery.add(call);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(actions, null));
        final source = File(p.join(root.path, 'test.png'))..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM'
            '/////w8AH+4F+7C4l8kAAAAASUVORK5CYII=',
          ),
        );
        final photo = MaxAttach(
          type: MaxAttachType.file,
          fileName: 'a.png',
          localPath: source.path,
        );
        final album = [
          photo,
          MaxAttach(
            type: MaxAttachType.photo,
            localPath: source.path,
            fileName: 'b.png',
          ),
          MaxAttach(
            type: MaxAttachType.file,
            fileName: 'enc.darkm',
            mimeType: 'image/png',
            localPath: source.path,
          ),
          MaxAttach(
            type: MaxAttachType.file,
            fileName: 'note.pdf',
            localPath: original.path,
          ),
        ];
        await tester.pumpWidget(
          chat(
            AttachPreview(
              attach: photo,
              album: album,
              chatId: 1,
              messageServerId: 9,
            ),
          ),
        );
        await tester.tap(find.text('a.png'));
        await _io(
          tester,
          () => find.byType(InteractiveViewer).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.byType(PhotoViewScreen), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        await tester.tap(find.byTooltip('Сохранить копию'));
        // The save spinner stays active behind the chooser.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('2'), findsOneWidget);
        expect(gallery, isEmpty);
        await tester.tap(find.text(all ? 'Все' : 'Только это'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _io(
          tester,
          () =>
              gallery.length == (all ? 2 : 1) &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty,
        );
        expect(
          gallery.map((c) => (c.arguments as Map)['name']),
          all ? ['a.png', 'b.png'] : ['a.png'],
        );
        expect(
          gallery.every(
            (c) =>
                c.method == 'saveToGallery' &&
                (c.arguments as Map)['mimeType'] == 'image/png',
          ),
          isTrue,
        );
        expect(calls, isEmpty);
        expect(source.existsSync(), isTrue);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets(
    'If the document viewer is unavailable the system saver opens without exposing cache path',
    (tester) async {
      await tester.pumpWidget(
        chat(
          AttachPreview(
            attach: MaxAttach(
              type: MaxAttachType.file,
              localPath: original.path,
              fileName: 'test.pdf',
            ),
            chatId: 1,
            messageServerId: 9,
          ),
        ),
      );
      expect(find.byTooltip('Сохранить копию'), findsOneWidget);
      await tester.tap(find.text('test.pdf'));
      await _io(
        tester,
        () =>
            calls.isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      expect((calls.single.arguments as Map)['name'], 'test.pdf');
      expect(find.textContaining(root.path), findsNothing);
      expect(original.readAsBytesSync(), [1, 2, 3]);
    },
    variant: platforms,
  );

  testWidgets(
    'Ordinary audio can be saved before playback without invoking the decoder',
    (tester) async {
      final source = File(p.join(root.path, 'initial.wav'))
        ..writeAsBytesSync('RIFF....WAVE'.codeUnits);
      await tester.pumpWidget(
        chat(
          AttachPreview(
            attach: MaxAttach(
              type: MaxAttachType.audio,
              localPath: source.path,
            ),
            chatId: 1,
            messageServerId: 9,
          ),
        ),
      );
      await tester.tap(find.byTooltip('Сохранить копию'));
      await _io(
        tester,
        () =>
            calls.isNotEmpty &&
            find.byTooltip('Сохранить копию').evaluate().isNotEmpty,
      );
      expect((calls.single.arguments as Map)['name'], 'audio.wav');
      expect(
        find.bySemanticsLabel(RegExp('Воспроизвести аудио')),
        findsOneWidget,
      );
      expect(source.existsSync(), isTrue);
      expect(root.listSync(), hasLength(2));
    },
    variant: platforms,
  );

  testWidgets(
    'Photo preview opens full-screen with a save action in the app bar',
    (tester) async {
      await tester.pumpWidget(
        chat(
          const AttachPreview(
            attach: MaxAttach(type: MaxAttachType.photo),
            chatId: 1,
            messageServerId: 9,
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.image_outlined));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoViewScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byTooltip('Сохранить копию'),
        ),
        findsOneWidget,
      );
    },
    variant: platforms,
  );

  testWidgets(
    'Incoming encrypted audio opens inline, requires export confirmation and disappears on lock',
    (tester) async {
      final dark = _Chat();
      final previous = VideoPlayerPlatform.instance;
      final player = FakeVoicePlayer();
      VideoPlayerPlatform.instance = player;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        chat(
          DarkAttachment(
            attach: MaxAttach(
              type: MaxAttachType.file,
              localPath: original.path,
              fileName: 'note.darkm',
            ),
            dark: dark,
            chatId: 1,
            messageId: 9,
          ),
        ),
      );
      expect(dark.reads, 0);
      await tester.tap(find.text('Открыть .darkm'));
      await _io(tester, () => player.playing.isNotEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Пауза')), findsOneWidget);
      expect(dark.reads, 1);
      expect(player.sources, ['audio.wav']);
      expect(calls, isEmpty);
      await tester.tap(find.byTooltip('Сохранить копию'));
      await tester.pumpAndSettle();
      expect(find.text('Сохранить без шифрования?'), findsOneWidget);
      await _io(
        tester,
        () => player.playing.isEmpty && root.listSync().length == 1,
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(player.starts, [1]);
      dark.unlocked = false;
      dark.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.byType(InlineVoicePlayer), findsNothing);
    },
    variant: platforms,
  );

  testWidgets(
    'A decrypted voice cannot start in the background or replay on resume',
    (tester) async {
      final dark = _Chat()..hold = Completer<void>();
      final previous = VideoPlayerPlatform.instance;
      final player = FakeVoicePlayer();
      VideoPlayerPlatform.instance = player;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        chat(
          DarkAttachment(
            attach: MaxAttach(
              type: MaxAttachType.file,
              localPath: original.path,
              fileName: 'note.darkm',
            ),
            dark: dark,
            chatId: 1,
            messageId: 9,
          ),
        ),
      );
      await tester.tap(find.text('Открыть .darkm'));
      await _io(tester, () => dark.reads > 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      dark.hold!.complete();
      await _io(
        tester,
        () => find.byType(InlineVoicePlayer).evaluate().isNotEmpty,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel(RegExp('Воспроизвести аудио')),
        findsOneWidget,
      );
      expect(player.starts, isEmpty);
      expect(root.listSync(), hasLength(1));
    },
    variant: platforms,
  );

  testWidgets(
    'Sent voice uses local duration without opening or sharing a document',
    (tester) async {
      final dark = _Chat()..duration = 8000;
      await tester.pumpWidget(
        chat(
          DarkAttachment(
            attach: const MaxAttach(
              type: MaxAttachType.file,
              fileName: 'note.darkm',
            ),
            dark: dark,
            chatId: 1,
            messageId: 9,
          ),
        ),
      );
      expect(find.byType(InlineVoicePlayer), findsOneWidget);
      expect(find.text('00:08'), findsOneWidget);
      expect(find.text('Открыть .darkm'), findsNothing);
      expect(dark.reads, 0);
      expect(calls, isEmpty);
    },
  );

  test(
    'Authenticated document still needs a recognized binary audio container',
    () {
      final playlist = Uint8List.fromList(
        '#EXTM3U\nhttps://example.invalid'.codeUnits,
      );
      final wav = Uint8List.fromList('RIFF....WAVE'.codeUnits);
      final aac = Uint8List.fromList([0xff, 0xf1, ...List.filled(40, 0)]);
      expect(privateVoiceSuffix((name: 'voice.aac', data: aac)), '.aac');
      expect(privateVoiceSuffix((name: 'voice.aac', data: playlist)), isNull);
      expect(privateVoiceSuffix((name: 'voice.darkm', data: wav)), isNull);
      expect(privateVoiceSuffix((name: 'voice.WAV', data: wav)), '.wav');
    },
  );
}
