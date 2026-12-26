import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';
import 'package:maxim_messenger/ui/widgets/voice_recorder_panel.dart';
import 'package:record/record.dart';

class _FakeMic extends Fake implements AudioRecorder {
  bool started = false;
  bool cancelled = false;
  bool stopped = false;
  bool released = false;
  bool granted = true;
  Completer<bool>? permission;
  bool paused = false;
  bool measured = false;
  final _states = StreamController<RecordState>.broadcast();
  final _audio = StreamController<Uint8List>();

  @override
  Future<bool> hasPermission() async =>
      permission == null ? granted : await permission!.future;

  @override
  Stream<RecordState> onStateChanged() => _states.stream;

  @override
  Future<Amplitude> getAmplitude() async {
    measured = true;
    return Amplitude(current: -18, max: -3);
  }

  @override
  Future<void> pause() async {
    paused = true;
    _states.add(RecordState.pause);
  }

  @override
  Future<void> resume() async {
    paused = false;
    _states.add(RecordState.record);
  }

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    started = true;
    _audio.add(Uint8List.fromList([1, 2, 3]));
    return _audio.stream;
  }

  @override
  Future<String?> stop() async {
    stopped = true;
    await _audio.close();
    return null;
  }

  @override
  Future<void> cancel() async => cancelled = true;

  @override
  Future<void> dispose() async {
    released = true;
    await _states.close();
    if (started && !_audio.isClosed) await _audio.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeMic mic;
  VoiceInput? sent;
  int sends = 0;
  late Uint8List original;

  Widget composer({bool protected = true, int revision = 1}) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          height: 60,
          child: ChatInput(
            key: ValueKey(revision),
            protected: protected,
            onSend: (_) async => fail('Unexpected text'),
            onAttach: (inputs) async {
              expect(mic.stopped && mic.released, isTrue);
              sends++;
              final clip = inputs.single as VoiceInput;
              original = clip.bytes;
              sent = VoiceInput(
                Uint8List.fromList(clip.bytes),
                protected: clip.protected,
                milliseconds: clip.durationMs!,
              );
            },
            createRecorder: () => mic,
          ),
        ),
      ),
    );
  }

  Future<void> open(WidgetTester tester, {bool protected = true}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    mic = _FakeMic();
    sends = 0;
    sent = null;
    await tester.pumpWidget(composer(protected: protected));
    expect(mic.started, isFalse);
  }

  Future<void> start(WidgetTester tester, {bool protected = true}) async {
    await open(tester, protected: protected);
    await tester.tap(find.byTooltip('Голосовое сообщение'));
    await tester.pump();
    await tester.pump();
    expect(mic.started, isTrue);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('00:02'), findsOneWidget);
    expect(mic.measured, isTrue);
    expect(sent, isNull);
  }

  testWidgets('Mic button only with empty input and enabled chat', (
    tester,
  ) async {
    await open(tester);
    expect(find.byTooltip('Голосовое сообщение'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'текст');
    await tester.pump();
    expect(find.byTooltip('Голосовое сообщение'), findsNothing);
    expect(find.byIcon(Icons.lock), findsOneWidget);
    expect(mic.started, isFalse);
  });

  testWidgets('Only explicit send returns bytes, after releasing the mic', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.byTooltip('Зашифровать и отправить'));
    await tester.pumpAndSettle();
    expect(mic.stopped && mic.released, isTrue);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
    expect(sent?.bytes, [1, 2, 3]);
    expect(sent?.protected, isTrue);
    expect(sent?.durationMs, 2000);
    expect(original, [0, 0, 0]);
    expect(sends, 1);
  });

  testWidgets('Pause excludes idle time and resume continues the same clip', (
    tester,
  ) async {
    await start(tester, protected: false);
    await tester.tap(find.byTooltip('Приостановить запись'));
    await tester.pump();
    expect(mic.paused, isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('00:02'), findsOneWidget);
    await tester.tap(find.byTooltip('Продолжить запись'));
    await tester.pump();
    expect(mic.paused, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('00:03'), findsOneWidget);
    expect(sent, isNull);
    await tester.tap(find.byTooltip('Отправить голосовое'));
    await tester.pumpAndSettle();
    expect(sent?.protected, isFalse);
    expect(sent?.durationMs, 3000);
    expect(sends, 1);
  });

  Future<TestGesture> hold(WidgetTester tester) async {
    final pointer = await tester.startGesture(
      tester.getCenter(find.byTooltip('Голосовое сообщение')),
    );
    await tester.pump();
    await tester.pump();
    return pointer;
  }

  testWidgets('Hold records and sends on release without confirmation', (
    tester,
  ) async {
    await open(tester, protected: false);
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(mic.started, isTrue);
    expect(find.text('← Отмена'), findsOneWidget);
    expect(find.text('00:02'), findsOneWidget);
    expect(find.byTooltip('Отправить голосовое'), findsNothing);
    expect(sent, isNull);
    await pointer.up();
    await tester.pumpAndSettle();
    expect(sends, 1);
    expect(sent?.durationMs, 2000);
    expect(sent?.protected, isFalse);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Only the mic pointer can finish a protected hold', (
    tester,
  ) async {
    await open(tester);
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    await tester.tapAt(const Offset(180, 28));
    await tester.pump();
    expect(sent, isNull);
    await pointer.up();
    await tester.pumpAndSettle();
    expect(sends, 1);
    expect(sent?.protected, isTrue);
  });

  testWidgets('Sliding left cancels even when the pointer returns', (
    tester,
  ) async {
    await open(tester);
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    await pointer.moveBy(const Offset(-90, 0));
    await tester.pump();
    await pointer.moveBy(const Offset(90, 0));
    await pointer.up();
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('System pointer cancel never sends a held clip', (tester) async {
    await open(tester);
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    await pointer.cancel();
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Releasing a short hold discards it and closes the mic', (
    tester,
  ) async {
    await open(tester);
    final pointer = await hold(tester);
    await tester.pump(const Duration(milliseconds: 600));
    await pointer.up();
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Release before first frame never opens the mic', (tester) async {
    await open(tester);
    final pointer = await tester.startGesture(
      tester.getCenter(find.byTooltip('Голосовое сообщение')),
    );
    await pointer.up(timeStamp: const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(mic.started, isFalse);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Release while awaiting permission cannot leave mic active', (
    tester,
  ) async {
    await open(tester);
    mic.permission = Completer<bool>();
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    await pointer.up();
    await tester.pumpAndSettle();
    mic.permission!.complete(true);
    await tester.pumpAndSettle();
    expect(mic.started, isFalse);
    expect(mic.released, isTrue);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Losing focus during a hold stops it without sending', (
    tester,
  ) async {
    await open(tester);
    final pointer = await hold(tester);
    await tester.pump(const Duration(seconds: 2));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pointer.up();
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
  });

  testWidgets('Back cancels hands-free recording', (tester) async {
    await start(tester);
    expect(sent, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(find.byType(VoiceRecorderPanel), findsNothing);
    expect(sent, isNull);
  });

  testWidgets('A second quick tap cannot send a just-started clip', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byTooltip('Голосовое сообщение'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byTooltip('Зашифровать и отправить'));
    await tester.pump();
    expect(sent, isNull);
    expect(mic.stopped, isFalse);
    await tester.tap(find.byTooltip('Удалить запись'));
    await tester.pumpAndSettle();
  });

  testWidgets('Sending a paused clip does not resume or duplicate it', (
    tester,
  ) async {
    await start(tester, protected: false);
    await tester.tap(find.byTooltip('Приостановить запись'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.byTooltip('Отправить голосовое'));
    await tester.pumpAndSettle();
    expect(mic.paused, isTrue);
    expect(sent?.durationMs, 2000);
    expect(sends, 1);
  });

  testWidgets('Cancel discards bytes, releases mic and sends nothing', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.byTooltip('Удалить запись'));
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
  });

  testWidgets('Permission denial never starts the recorder', (tester) async {
    await open(tester);
    mic.granted = false;
    await tester.tap(find.byTooltip('Голосовое сообщение'));
    await tester.pumpAndSettle();
    expect(mic.started, isFalse);
    expect(mic.released, isTrue);
    expect(sent, isNull);
    expect(find.textContaining('Нет доступа'), findsOneWidget);
  });

  testWidgets('Backgrounding cancels recording without automatic restart', (
    tester,
  ) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(find.text('Запись отменена.'), findsOneWidget);
    expect(sent, isNull);
  });

  testWidgets('Chat change releases the mic and disables sending', (
    tester,
  ) async {
    await start(tester);
    await tester.pumpWidget(composer(revision: 2));
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(find.byTooltip('Зашифровать и отправить'), findsNothing);
    expect(sent, isNull);
  });

  testWidgets('Protection change discards paused recording', (tester) async {
    await start(tester);
    await tester.tap(find.byTooltip('Приостановить запись'));
    await tester.pump();
    await tester.pumpWidget(composer(protected: false));
    await tester.pumpAndSettle();
    expect(mic.cancelled && mic.released, isTrue);
    expect(sent, isNull);
  });

  testWidgets('Time limit stops capture without sending', (tester) async {
    await start(tester);
    await tester.pump(const Duration(seconds: 298));
    await tester.pumpAndSettle();
    expect(find.text('05:00'), findsOneWidget);
    expect(mic.stopped && mic.released, isTrue);
    expect(sent, isNull);
    await tester.tap(find.byTooltip('Удалить запись'));
    await tester.pumpAndSettle();
    expect(sent, isNull);
  });

  test(
    'Voice uses the same protection, rejects downgrade, removes plain temporary files',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('maxim-voice-');
      addTearDown(() => dir.delete(recursive: true));
      final dark = DarkChat(
        binding: () async => 'maxim_dm_v1_1_chat_9',
        cache: () async => dir,
      );
      addTearDown(dark.dispose);
      await dark.ready;
      VoiceInput make(bool protected) => VoiceInput(
        Uint8List.fromList([3, 4, 5]),
        protected: protected,
        milliseconds: 1200,
      );
      await expectLater(
        dark.dispatch(
          revision: dark.revision,
          text: '',
          inputs: [make(true)],
          deliver: (_, files) async => fail('Unexpected plain send'),
        ),
        throwsA(isA<DarkChatError>()),
      );
      await expectLater(
        dark.dispatch(
          revision: dark.revision,
          text: '',
          inputs: [make(false)],
          deliver: (_, files) async {
            expect(files.single.type, MaxAttachType.audio);
            expect(await File(files.single.path).readAsBytes(), [3, 4, 5]);
            throw const SocketException('test error');
          },
        ),
        throwsA(isA<SocketException>()),
      );
      expect(await dir.list().isEmpty, isTrue);
      await dark.configure(dark.revision, 'secret');
      await dark.dispatch(
        revision: dark.revision,
        text: '',
        inputs: [make(true)],
        deliver: (text, files) async {
          expect(text, isEmpty);
          final wire = files.single;
          expect(wire.type, MaxAttachType.file);
          expect(wire.path, endsWith('.darkm'));
          expect(wire.durationMs, isNull);
          expect((await dir.list().toList()).single.path, wire.path);
          final opened = await dark.openFile(wire.path, dark.revision);
          expect(opened.name, 'voice.aac');
          expect(opened.data, [3, 4, 5]);
        },
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
