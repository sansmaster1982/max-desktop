import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/chat_text_key_android.dart' as android;
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/state/dark_chat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const phrase = ' тест e\u0301 🔑 ';
  const text = 'Привет! 🖐';
  const out = MethodChannel('maxim/outgoing_text_key');
  const incoming = MethodChannel('maxim/chat_text_key');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(out, null);
    messenger.setMockMethodCallHandler(incoming, null);
  });

  test('Outgoing channel is independent of a busy history reader', () async {
    final gate = Completer<Uint8List>();
    messenger.setMockMethodCallHandler(incoming, (_) => gate.future);
    messenger.setMockMethodCallHandler(out, (call) async {
      expect(call.method, 'deriveV1');
      expect(call.arguments['salt'], hasLength(16));
      return Uint8List.fromList(List.filled(32, 42)).asUnmodifiableView();
    });
    final read = android.derive(Uint8List(3), Uint8List(16));
    final password = Uint8List.fromList([1, 2]);
    final key = await android.derive(password, Uint8List(16), outgoing: true);
    expect(password, [0, 0]);
    expect(key!.first, 42);
    key.fillRange(0, 32, 0);
    expect(gate.isCompleted, isFalse);
    gate.complete(Uint8List(32));
    expect(await read, hasLength(32));
  });

  test('One prepared packet can never be used for two texts', () async {
    final first = DarkMessage.prepareText(phrase);
    final packet = first.seal(text);
    await expectLater(first.seal('другой'), throwsFormatException);
    final body = await packet;
    await expectLater(first.seal(text), throwsFormatException);
    final second = DarkMessage.prepareText(phrase);
    await second.ready;
    final other = await second.seal(text);
    final a = base64Decode(body);
    final b = base64Decode(other);
    expect(a.sublist(0, 2), [1, 1]);
    expect(a.sublist(2, 18), isNot(b.sublist(2, 18)));
    expect(a.sublist(18, 30), isNot(b.sublist(18, 30)));
    for (final value in [body, other]) {
      expect(await DarkMessage.decryptText(value, phrase), text);
    }
  });

  test(
    'Cancel before or after preparation, including invalid drafts',
    () async {
      final cancelled = DarkMessage.prepareText(phrase)..dispose();
      await cancelled.ready;
      await expectLater(cancelled.seal(text), throwsFormatException);
      final pending = DarkMessage.prepareText(phrase);
      await pending.ready;
      pending.dispose();
      await expectLater(pending.seal(text), throwsFormatException);
      final invalid = DarkMessage.prepareText('');
      await invalid.ready;
      await expectLater(invalid.seal(text), throwsFormatException);
    },
  );

  group('Protected sends', () {
    late DarkChat chat;
    late String owner;
    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      owner = 'maxim_dm_v1_42_peer_77';
      chat = DarkChat(binding: () async => owner);
      await chat.ready;
      await chat.configure(chat.revision, phrase);
    });
    tearDown(() => chat.dispose());

    test(
      'Prepare while typing, encrypt only the two final drafts in order',
      () async {
        final delivered = <String>[];
        final revision = chat.revision;
        final sent = Completer<void>();
        final ack = Completer<void>();
        Future<void> send(String message) => chat.queueText(
          revision: revision,
          text: message,
          ordinaryOnly: false,
          deliver: (body) async {
            expect(body, isNot(message));
            delivered.add(body);
            if (!sent.isCompleted) {
              sent.complete();
              await ack.future;
            }
          },
        );
        await chat.prepareText(revision);
        await chat.prepareText(revision);
        expect(delivered, isEmpty);
        final one = send('первое');
        await sent.future;
        await chat.prepareText(revision);
        final two = send('второе');
        expect(delivered, hasLength(1));
        ack.complete();
        await Future.wait([one, two]);
        expect(delivered, hasLength(2));
        expect(
          await DarkMessage.decryptText(delivered.first, phrase),
          'первое',
        );
        expect(await DarkMessage.decryptText(delivered.last, phrase), 'второе');
      },
    );

    test('Changing the account after preparation stops delivery', () async {
      final revision = chat.revision;
      await chat.prepareText(revision);
      owner = 'maxim_dm_v1_43_peer_77';
      await expectLater(
        chat.queueText(
          revision: revision,
          text: text,
          ordinaryOnly: false,
          deliver: (_) async => fail('delivered to another account'),
        ),
        throwsA(isA<DarkChatError>()),
      );
      expect(chat.failed, isTrue);
    });

    test(
      'Lock while preparing invalidates the draft and old session',
      () async {
        final revision = chat.revision;
        final ready = chat.prepareText(revision);
        chat.lockForBackground();
        await ready;
        await expectLater(
          chat.queueText(
            revision: revision,
            text: text,
            ordinaryOnly: false,
            deliver: (_) async => fail('delivered after lock'),
          ),
          throwsA(isA<DarkChatError>()),
        );
        expect(chat.unlocked, isFalse);
      },
    );
  });
}
