import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';

class _Session extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedIn);
}

class _Client extends Fake implements MaxClient {
  @override
  int? get myProfileId => 42;
}

class _Messages extends Fake implements MessagesRepository {
  @override
  Future<String?> darkBindingFor(int owner, int chatId, {int? hint}) async =>
      'maxim_dm_v1_${owner}_peer_77';

  @override
  Future<void> holdUnprotected(int chatId, String binding) async {
    expect(chatId, 55);
    expect(binding, 'maxim_dm_v1_42_peer_77');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const binding = 'maxim_dm_v1_42_peer_77';
  const phrase = '  Общий пароль 🔑 с пробелами  ';
  const storage = FlutterSecureStorage();
  final secrets = SecureStorage(storage);
  final blocked = throwsA(isA<DarkChatError>());
  const timeout = Timeout(Duration(minutes: 3));
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<DarkChat> open([String key = binding]) async {
    final chat = DarkChat(binding: () async => key);
    addTearDown(chat.dispose);
    await chat.ready;
    return chat;
  }

  Future<void> checkBlocked(DarkChat chat) async {
    expect(chat.writable, isFalse);
    await expectLater(
      chat.dispatch(
        revision: chat.revision,
        text: 'private',
        deliver: (_, _) async => fail('Delivered without protection'),
      ),
      blocked,
    );
    await expectLater(chat.exportQr(chat.revision, 'Test', '123456'), blocked);
  }

  testWidgets(
    'Resume only restores chats locked by the background timer',
    (tester) async {
      await secrets.writeMyUserId(42);
      final drafts = Directory.systemTemp.createTempSync('maxim-resume-test-');
      addTearDown(() => drafts.deleteSync(recursive: true));
      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWith(
            (_) => SecureStorage(storage, () async => drafts),
          ),
          maxClientProvider.overrideWithValue(_Client()),
          sessionProvider.overrideWith(_Session.new),
          messagesRepositoryProvider.overrideWith((_) async => _Messages()),
        ],
      );
      addTearDown(container.dispose);
      final provider = darkChatProvider(55);
      await tester.runAsync(() async {
        final chat = container.read(provider);
        await chat.ready;
        await chat.configure(chat.revision, phrase, remember: true);
      });
      expect(container.read(provider).unlocked, isTrue);
      final state = tester.binding.handleAppLifecycleStateChanged;
      final windows = defaultTargetPlatform == TargetPlatform.windows;
      Future<void> cycle() async {
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.hidden);
        if (!windows) state(AppLifecycleState.paused);
        await tester.pump(const Duration(minutes: 1));
        expect(container.read(provider).unlocked, isFalse);
        if (!windows) state(AppLifecycleState.hidden);
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
      }

      await cycle();
      await tester.runAsync(() async {
        final resumed = container.read(provider);
        await resumed.ready;
        expect(resumed.unlocked, isTrue);
        await resumed.lock();
      });
      await cycle();
      await checkBlocked(container.read(provider));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
    timeout: const Timeout(Duration(seconds: 45)),
  );

  test(
    'A background lock during the send check cancels delivery but allows restore',
    () async {
      var lockOnCheck = false;
      late final DarkChat chat;
      chat = DarkChat(
        binding: () async {
          if (lockOnCheck) chat.lockForBackground();
          return binding;
        },
      );
      addTearDown(chat.dispose);
      await chat.ready;
      await chat.configure(chat.revision, phrase, remember: true);
      final fingerprint = chat.fingerprint;

      lockOnCheck = true;
      await expectLater(
        chat.dispatch(
          revision: chat.revision,
          text: 'private',
          deliver: (_, _) async => fail('Delivered after background lock'),
        ),
        blocked,
      );
      expect(chat.failed, isFalse);
      expect(chat.needsRestore, isTrue);
      await checkBlocked(chat);
      final resumed = await open();
      expect(resumed.unlocked, isTrue);
      expect(resumed.fingerprint, fingerprint);
    },
    timeout: timeout,
  );

  test(
    'Opt-in survives restart and background, manual lock forgets it',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase, remember: true);
      final fingerprint = chat.fingerprint;
      expect(chat.remembered, isTrue);
      expect(await secrets.readDarkPassword(binding), phrase);
      expect((await open('maxim_dm_v1_43_peer_77')).unlocked, isFalse);
      expect((await open('maxim_dm_v1_42_chat_77')).unlocked, isFalse);

      chat.lockForBackground();
      expect(chat.remembered, isTrue);
      await checkBlocked(chat);
      final resumed = await open();
      expect(resumed.fingerprint, fingerprint);
      expect(resumed.remembered, isTrue);
      final code = await resumed.exportQr(
        resumed.revision,
        'Чат\n42',
        '000012',
      );
      expect(await DarkChatQr.decode(code, '000012'), (
        name: 'Чат 42',
        phrase: phrase,
      ));
      await resumed.dispatch(
        revision: resumed.revision,
        text: 'private',
        deliver: (body, _) async {
          expect(isDarkText(body), isTrue);
          expect(await DarkMessage.decryptText(body, phrase), 'private');
        },
      );
      final locking = resumed.lock();
      expect(resumed.unlocked, isFalse);
      await locking;
      expect(await secrets.readDarkPassword(binding), isNull);
      final reopened = await open();
      expect(reopened.enabled, isTrue);
      await checkBlocked(reopened);
      await expectLater(
        reopened.configure(reopened.revision, 'wrong', remember: true),
        blocked,
      );
      expect(await secrets.readDarkPassword(binding), isNull);
      await reopened.configure(reopened.revision, phrase, remember: true);
      expect(reopened.remembered, isTrue);
    },
    timeout: timeout,
  );

  test(
    'An unlocked chat can opt in and out without losing its draft',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase);
      expect(chat.remembered, isFalse);
      expect(await secrets.readDarkPassword(binding), isNull);
      final revision = chat.revision;
      await chat.setRemembered(revision, true);
      expect(await secrets.readDarkPassword(binding), phrase);
      await chat.setRemembered(revision, false);
      expect(chat.current(revision), isTrue);
      expect(chat.unlocked, isTrue);
      expect(await secrets.readDarkPassword(binding), isNull);
      await checkBlocked(await open());

      await chat.setRemembered(revision, true);
      await chat.configure(chat.revision, 'new', remember: true);
      expect(await secrets.readDarkPassword(binding), 'new');
      final reopened = await open();
      expect(reopened.fingerprint, chat.fingerprint);
      await reopened.configure(reopened.revision, null, remember: true);
      expect(reopened.enabled, isFalse);
      expect(await secrets.readDarkPassword(binding), isNull);
      expect(await storage.read(key: binding), isNull);
    },
    timeout: timeout,
  );

  test(
    'Pausing is opt-in, scoped and cannot unlock or encrypt until resumed',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase, remember: true);
      final verified = await storage.read(key: binding);
      expect(verified, isNotNull);
      final fingerprint = chat.fingerprint;
      await chat.configure(chat.revision, null, remember: true);
      expect(await secrets.darkRequired(binding), isFalse);
      final paused = await open();
      expect(paused.canResume, isTrue);
      expect(paused.unlocked, isFalse);
      expect(paused.enabled, isFalse);
      expect((await open('maxim_dm_v1_43_peer_77')).canResume, isFalse);
      await paused.resumeEncryption(paused.revision);
      expect(paused.fingerprint, fingerprint);
      expect(await storage.read(key: binding), verified);
      expect(await secrets.readDarkPassword('${binding}_paused'), isNull);
      expect((await open()).unlocked, isTrue);
      await paused.configure(paused.revision, null, remember: true);
      await paused.forgetPaused(paused.revision);
      expect((await open()).canResume, isFalse);
      await expectLater(paused.resumeEncryption(paused.revision), blocked);
      await paused.configure(paused.revision, phrase);
      await paused.configure(paused.revision, null);
      expect((await open()).canResume, isFalse);
      await paused.configure(paused.revision, phrase);
      await paused.configure(paused.revision, null, remember: true);
      expect((await open()).canResume, isTrue);
    },
    timeout: timeout,
  );

  test(
    'Opt-in restores only remembered active and paused chats on fresh login',
    () async {
      const pausedKey = 'maxim_dm_v1_42_peer_78';
      const manualKey = 'maxim_dm_v1_42_peer_79';
      await secrets.saveAccount(id: 42, kind: 'web', token: 'first');
      final active = await open();
      await active.configure(active.revision, phrase, remember: true);
      final paused = await open(pausedKey);
      await paused.configure(paused.revision, phrase, remember: true);
      await paused.configure(paused.revision, null, remember: true);
      final manual = await open(manualKey);
      await manual.configure(manual.revision, phrase);
      final packet = await DarkMessage.encryptText('до выхода', phrase);
      await secrets.wipe(keepDarkPasswordsFor: 42);
      expect(await secrets.readToken(), isNull);
      await secrets.saveAccount(id: 43, kind: 'web', token: 'another');
      final other = await open('maxim_dm_v1_43_peer_77');
      expect(other.unlocked, isFalse);
      expect(other.remembered, isFalse);
      await secrets.wipe();
      await secrets.saveAccount(id: 42, kind: 'web', token: 'again');
      final restored = await open();
      expect(restored.unlocked, isTrue);
      expect(
        await restored.reveal(packet, restored.revision, () => true),
        'до выхода',
      );
      final resumed = await open(pausedKey);
      expect(resumed.enabled, isFalse);
      expect(resumed.canResume, isTrue);
      await resumed.resumeEncryption(resumed.revision);
      expect(resumed.unlocked, isTrue);
      expect((await open(manualKey)).unlocked, isFalse);
      expect(await secrets.readDarkPassword(manualKey), isNull);
    },
    timeout: timeout,
  );

  test('Logout removes a paused password', () async {
    await secrets.writeMyUserId(42);
    final chat = await open();
    await chat.configure(chat.revision, phrase, remember: true);
    await chat.configure(chat.revision, null, remember: true);
    await secrets.wipe();
    expect((await open()).canResume, isFalse);
    await expectLater(chat.resumeEncryption(chat.revision), blocked);
  }, timeout: timeout);

  test(
    'A failed pause cannot silently disable protection or discard a saved password',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase, remember: true);
      FlutterSecureStorage.setMockInitialValues(
        Map.unmodifiable(await storage.readAll()),
      );
      await expectLater(
        chat.configure(chat.revision, null, remember: true),
        blocked,
      );
      expect(chat.failed, isTrue);
      expect(await secrets.darkRequired(binding), isTrue);
      expect(await secrets.readDarkPassword(binding), phrase);
    },
    timeout: timeout,
  );

  test(
    'Logout clears saved passwords while keeping encryption required',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase, remember: true);
      await secrets.writeMyUserId(42);
      await secrets.writeDarkPassword('maxim_dm_v1_42_chat_78', 'other');
      await secrets.wipe();
      expect(await secrets.readDarkPassword(binding), isNull);
      expect(await secrets.readDarkPassword('maxim_dm_v1_42_chat_78'), isNull);
      final afterLogin = await open();
      expect(afterLogin.enabled, isTrue);
      await checkBlocked(afterLogin);
    },
    timeout: timeout,
  );

  test(
    'A missing verifier or a storage failure cannot enable open sends',
    () async {
      final ordinary = await open();
      await secrets.writeDarkPassword(binding, phrase);
      await expectLater(
        ordinary.dispatch(
          revision: ordinary.revision,
          text: 'private',
          deliver: (_, _) async => fail('Delivered despite orphaned password'),
        ),
        blocked,
      );
      final damaged = await open();
      expect(damaged.failed, isTrue);
      await checkBlocked(damaged);

      await secrets.writeDarkPassword(binding, null);
      final chat = await open();
      await chat.configure(chat.revision, phrase);
      FlutterSecureStorage.setMockInitialValues(
        Map.unmodifiable(await storage.readAll()),
      );
      await expectLater(chat.setRemembered(chat.revision, true), blocked);
      expect(chat.failed, isTrue);
      await checkBlocked(chat);
      await checkBlocked(await open());
    },
    timeout: timeout,
  );

  test(
    'A saved password cannot unlock a verifier copied from another account',
    () async {
      final chat = await open();
      await chat.configure(chat.revision, phrase, remember: true);
      const copy = 'maxim_dm_v1_43_peer_77';
      await storage.write(key: copy, value: await storage.read(key: binding));
      await secrets.writeDarkPassword(copy, phrase);
      final copied = await open(copy);
      expect(copied.enabled, isTrue);
      expect(copied.remembered, isFalse);
      await checkBlocked(copied);
      expect(await secrets.readDarkPassword(copy), isNull);
      expect(await secrets.readDarkPassword(binding), phrase);
    },
    timeout: timeout,
  );
}
