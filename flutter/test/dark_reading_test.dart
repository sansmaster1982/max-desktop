import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/chat_text_key_android.dart' as android;
import 'package:maxim_messenger/state/dark_chat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('maxim/chat_text_key');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Provider uses byte arrays and clears its temporary password', () async {
    final password = Uint8List.fromList([1, 2, 3]);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'deriveV1');
      expect(call.arguments['password'], [1, 2, 3]);
      expect(call.arguments['salt'], hasLength(16));
      return Uint8List(32);
    });
    expect(await android.derive(password, Uint8List(16)), hasLength(32));
    expect(password, [0, 0, 0]);
  });

  test(
    'Unavailable or malformed platform result requests portable path',
    () async {
      for (final reply in [null, Uint8List(31), Uint8List(33)]) {
        messenger.setMockMethodCallHandler(channel, (call) async => reply);
        final bytes = Uint8List.fromList([1, 2, 3]);
        expect(await android.derive(bytes, Uint8List(16)), isNull);
        expect(bytes, [0, 0, 0]);
      }
      messenger.setMockMethodCallHandler(channel, null);
      expect(await android.derive(Uint8List(1), Uint8List(16)), isNull);
    },
  );

  testWidgets('Lost platform reply unblocks the reader', (tester) async {
    final pending = Completer<Uint8List>();
    messenger.setMockMethodCallHandler(channel, (_) => pending.future);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final read = android.derive(bytes, Uint8List(16));
    await tester.pump(const Duration(seconds: 21));
    expect(await read, isNull);
    expect(bytes, [0, 0, 0]);
    pending.complete(Uint8List(32));
    await tester.pump();
  });

  // Same synthetic Python packet as dark_message_test.dart.
  const packet =
      'AQEAAQIDBAUGBwgJCgsMDQ4PAAECAwQFBgcICQoLkT8k8tTzmjkP69/dnUvK'
      'NczjQNz8EDNZT2pnsexflYabG8aefcEOT09Zgw==';
  const phrase = ' ключ e\u0301 🔑 ';
  const plain = '\ufeffПривет, Max! 🌐\n';
  test(
    'Delayed initial restore stays locked after background timeout',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      const account = 'maxim_dm_v1_42_peer_77';
      final origin = DarkChat(binding: () async => account);
      await origin.ready;
      await origin.configure(origin.revision, phrase, remember: true);
      origin.dispose();
      final blocked = Completer<String>();
      final restored = DarkChat(binding: () => blocked.future);
      addTearDown(restored.dispose);
      restored.pauseReading();
      restored.lockForBackground();
      expect(restored.needsRestore, isTrue);
      blocked.complete(account);
      await restored.ready;
      expect(restored.unlocked, isFalse);
      expect(restored.remembered, isTrue);
      expect(restored.needsRestore, isTrue);
      final fresh = DarkChat(binding: () async => account);
      addTearDown(fresh.dispose);
      await fresh.ready;
      expect(fresh.unlocked, isTrue);
      expect(fresh.needsRestore, isFalse);
    },
  );

  test(
    'Pause, resume, repeat read and lock stay scoped to one session',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final chat = DarkChat(binding: () async => 'maxim_dm_v1_42_peer_77');
      addTearDown(chat.dispose);
      await chat.ready;
      await chat.configure(chat.revision, phrase);
      final revision = chat.revision;
      chat.pauseReading();
      var finished = false;
      final read = chat
          .reveal(packet, revision, () => true)
          .whenComplete(() => finished = true);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      chat.resumeReading();
      expect(await read, plain);
      // A cached request finishes in microtasks, before the next event.
      expect(
        await Future.any([
          chat.reveal(packet, revision, () => true),
          Future<String?>.delayed(Duration.zero, () => null),
        ]),
        plain,
      );
      expect(await chat.reveal(packet, revision, () => false), isNull);
      chat.pauseReading();
      final queued = chat.reveal(packet, revision, () => true);
      await Future<void>.delayed(Duration.zero);
      chat.lockForBackground();
      expect(await queued, isNull);
      chat.resumeReading();
      expect(await chat.reveal(packet, revision, () => true), isNull);
      expect(await chat.reveal(packet, chat.revision, () => true), isNull);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
