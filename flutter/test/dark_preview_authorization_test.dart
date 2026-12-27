import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/core/device_auth.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/device_protection.dart';

const _key = 'maxim_dm_v1_42_peer_77';
const _phrase = '   тестовый пароль   ';
const _slot = 'maxim_dm_password_${_key}_paused';

class _Device implements DeviceAuth {
  int prompts = 0;
  DeviceAuthResult result = DeviceAuthResult.verified;
  final started = Completer<void>();
  Completer<DeviceAuthResult>? pending;

  @override
  Future<DeviceAuthResult> verify(String reason) async {
    prompts++;
    if (!started.isCompleted) started.complete();
    return pending == null ? result : await pending!.future;
  }
}

class _Audit extends MapView<String, String> {
  _Audit(String saved) : super({_slot: saved});
  int reads = 0;

  @override
  String? operator [](Object? key) {
    if (key == _slot) reads++;
    return super[key];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String saved;
  late String packet;
  late String verifier;
  late _Device device;
  late _Audit audit;
  late DeviceProtection protection;
  late DarkChat chat;
  late String currentKey;
  late Object revision;
  bool active() => true;

  setUpAll(() async {
    verifier = await DarkMessage.encryptText(_key, _phrase);
    saved = jsonEncode({'key': _key, 'verifier': verifier, 'phrase': _phrase});
    packet = await DarkMessage.encryptText('private', _phrase);
  });

  setUp(() async {
    currentKey = _key;
    audit = _Audit(saved);
    FlutterSecureStorage.setMockInitialValues(audit);
    device = _Device();
    protection = DeviceProtection(storage: SecureStorage(), auth: device);
    addTearDown(protection.dispose);
    await protection.load();
    chat = DarkChat(
      binding: () async => currentKey,
      authorizePreview: protection.authorizePreview,
      authorizeResume: (key) async {
        final allowed = await protection.authorizeResume(key);
        if (!allowed && protection.error != null) {
          throw DarkChatError(protection.error!);
        }
        return allowed;
      },
    );
    addTearDown(chat.dispose);
    await chat.ready;
    revision = chat.revision;
    expect(chat.canResume, isTrue);
    expect(audit.reads, 0);
  });

  test(
    'Each paused preview verifies once without unlocking the conversation',
    () async {
      expect(protection.requiresResume(_key), isFalse);
      expect(await chat.previewSavedText(packet, revision, active), 'private');
      expect(device.prompts, 1);
      expect(await chat.reveal(packet, revision, active), isNull);
      device.result = DeviceAuthResult.canceled;
      expect(await chat.previewSavedText(packet, revision, active), isNull);
      expect(device.prompts, 2);
      expect(chat.current(revision) && chat.canResume, isTrue);
      expect(chat.unlocked || chat.enabled || chat.remembered, isFalse);
      expect(audit, {_slot: saved});
      await chat.dispatch(
        revision: revision,
        text: 'ordinary',
        deliver: (body, _) async => expect(body, 'ordinary'),
      );
    },
  );

  test(
    'A file needs its own approval and allows manual access after cancel',
    () async {
      final dir = await Directory.systemTemp.createTemp('maxim-preview-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/sample.darkm');
      final bytes = Uint8List.fromList([10, 11, 12]);
      await file.writeAsBytes(
        await DarkMessage.encryptDocument('sample.txt', bytes, _phrase),
      );
      device.result = DeviceAuthResult.unavailable;
      expect(await chat.previewSavedFile(file.path, revision, active), isNull);
      expect(audit.reads, 0);
      expect(
        (await chat.openFile(file.path, revision, password: _phrase)).data,
        bytes,
      );
      device.result = DeviceAuthResult.verified;
      final item = await chat.previewSavedFile(file.path, revision, active);
      expect(item?.name, 'sample.txt');
      expect(item?.data, bytes);
      expect(device.prompts, 2);
      expect(chat.unlocked || chat.enabled, isFalse);
      expect(audit, {_slot: saved});
    },
  );

  test(
    'Unavailable or cancelled device auth never reads paused credentials',
    () async {
      for (final result in DeviceAuthResult.values) {
        if (result == DeviceAuthResult.verified) continue;
        device.result = result;
        expect(await chat.previewSavedText(packet, revision, active), isNull);
        expect(audit.reads, 0);
      }
      expect(chat.current(revision) && chat.canResume, isTrue);
      expect(await DarkMessage.decryptText(packet, _phrase), 'private');
    },
  );

  test(
    'No saved password, stale route, or locked app never prompts for preview',
    () async {
      expect(await chat.previewSavedText(packet, Object(), active), isNull);
      expect(
        await chat.previewSavedText(packet, revision, () => false),
        isNull,
      );
      audit.remove(_slot);
      expect(await chat.previewSavedText(packet, revision, active), isNull);
      expect(device.prompts, 0);
      audit[_slot] = saved;
      await protection.setAppLock(true);
      protection.lifecycle(AppLifecycleState.hidden);
      protection.lifecycle(AppLifecycleState.resumed);
      expect(protection.locked, isTrue);
      expect(await chat.previewSavedText(packet, revision, active), isNull);
      expect(device.prompts, 1);
      expect(audit.reads, 0);
    },
  );

  for (final change in ['owner', 'route', 'lock', 'dismiss', 'pause']) {
    test(
      'A second request and stale $change cannot obtain a saved password',
      () async {
        device.pending = Completer();
        var visible = true;
        final first = chat.previewSavedText(packet, revision, () => visible);
        await device.started.future;
        expect(chat.previewPromptActive, isTrue);
        expect(await chat.previewSavedText(packet, revision, active), isNull);
        expect(device.prompts, 1);
        switch (change) {
          case 'owner':
            currentKey = 'maxim_dm_v1_43_peer_77';
          case 'route':
            chat.cancelPendingApproval();
          case 'lock':
            chat.lockForBackground();
          case 'dismiss':
            visible = false;
          case 'pause':
            chat.pauseReading();
        }
        device.pending!.complete(DeviceAuthResult.verified);
        expect(await first, isNull);
        expect(chat.previewPromptActive, isFalse);
        expect(audit.reads, 0);
        expect(chat.unlocked || chat.enabled || chat.busy, isFalse);
      },
    );
  }

  test('Stale and damaged paused records cannot authorize reading', () async {
    for (final record in [
      'bad',
      saved.replaceFirst(_key, 'other'),
      saved.replaceFirst(_phrase, 'other'),
    ]) {
      audit[_slot] = record;
      expect(await chat.previewSavedText(packet, revision, active), isNull);
      expect(audit[_slot], record);
      expect(chat.current(revision) && chat.canResume, isTrue);
    }
  });

  test(
    'Resume fallback only accepts the original password after a failed prompt',
    () async {
      expect(await protection.setConfirmResume(true), isTrue);
      for (final result in [
        DeviceAuthResult.canceled,
        DeviceAuthResult.unavailable,
      ]) {
        device.result = result;
        await expectLater(
          chat.resumeEncryption(revision),
          throwsA(isA<DarkResumeCancelled>()),
        );
      }
      expect(audit.reads, 0);
      for (final wrong in ['', _phrase.trim()]) {
        await expectLater(
          chat.resumeWithPassword(revision, wrong),
          throwsA(isA<DarkChatError>()),
        );
        expect(chat.current(revision) && chat.canResume, isTrue);
        expect(chat.enabled || chat.unlocked || chat.busy, isFalse);
        expect(audit[_slot], saved);
      }
      await chat.resumeWithPassword(revision, _phrase);
      expect(device.prompts, 3);
      expect(chat.enabled && chat.unlocked && chat.remembered, isTrue);
      expect(audit[_key], verifier);
      expect(audit.containsKey(_slot), isFalse);
      expect(await chat.reveal(packet, chat.revision, active), 'private');
      await expectLater(
        chat.resumeWithPassword(chat.revision, 'new'),
        throwsA(isA<DarkChatError>()),
      );
    },
  );

  test(
    'Resuming manually never grants permission to forget or replace the password',
    () async {
      await protection.setConfirmResume(true);
      device.result = DeviceAuthResult.canceled;
      await expectLater(
        chat.forgetPaused(revision),
        throwsA(isA<DarkResumeCancelled>()),
      );
      await expectLater(
        chat.configure(revision, 'new'),
        throwsA(isA<DarkResumeCancelled>()),
      );
      expect(audit.reads, 0);
      expect(chat.canResume, isTrue);
    },
  );
}
