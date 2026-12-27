import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/dark_outbox_policy.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';

const _backend = FlutterSecureStorage();
final _chat = DarkOutboxPolicy.binding(18, 42, true, null);
final _peer = DarkOutboxPolicy.binding(18, 42, false, 42);
final _other = DarkOutboxPolicy.binding(180, 42, true, null);

late Directory _directory;

SecureStorage _storage() => SecureStorage(_backend, () async => _directory);

Future<SecureStorage> _login() async {
  FlutterSecureStorage.setMockInitialValues({});
  _directory = await Directory.systemTemp.createTemp('maxim-local-draft-test-');
  final created = _directory;
  addTearDown(() => created.delete(recursive: true));
  final storage = _storage();
  await storage.saveAccount(id: 18, kind: 'web', token: 'test-only');
  return storage;
}

Future<DarkChat> _open(SecureStorage storage) async {
  final chat = DarkChat(
    binding: () async => _chat,
    desktopStorage: storage,
    storage: _backend,
  );
  await chat.ready;
  addTearDown(chat.dispose);
  return chat;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Rapid edits survive a new session and stay scoped to a dialog',
    () async {
      final storage = await _login();
      final first = (await _open(storage)).desktopDraft!;
      first.text = 'a';
      first.text = 'ab';
      first.text = 'текст\nсо второй строкой 🥳 ';
      await first.settled;
      expect((await DesktopDraft.open(storage, _peer)).text, isEmpty);
      final file =
          _directory.listSync(recursive: true).whereType<File>().single;
      expect(
        utf8.decode(await file.readAsBytes(), allowMalformed: true),
        isNot(contains(first.text)),
      );
      final restarted = await _open(_storage());
      expect(restarted.desktopDraft!.text, first.text);
      restarted.desktopDraft!.text = '';
      await restarted.desktopDraft!.settled;
      expect((await DesktopDraft.open(_storage(), _chat)).text, isEmpty);
    },
  );

  test(
    'Replace the previous version and reject a draft from a different chat',
    () async {
      final storage = await _login();
      final a = await DesktopDraft.open(storage, _chat);
      final b = await DesktopDraft.open(storage, _peer);
      a.text = 'earlier';
      await a.settled;
      a.text = 'last edit on close';
      await a.settled;
      expect((await DesktopDraft.open(_storage(), _chat)).text, a.text);
      b.text = 'other dialog';
      await b.settled;
      final files = _directory.listSync(recursive: true).whereType<File>();
      expect(files, hasLength(2));
      final first = files.singleWhere(
        (file) => file.path.endsWith('$_chat.draft'),
      );
      final second = files.singleWhere(
        (file) => file.path.endsWith('$_peer.draft'),
      );
      await first.copy(second.path);
      expect((await DesktopDraft.open(_storage(), _peer)).text, isEmpty);
      expect((await DesktopDraft.open(_storage(), _chat)).text, a.text);
      await storage.wipe();
      expect(_directory.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  test(
    'Switch keeps each profile isolated and logout erases its drafts',
    () async {
      final storage = await _login();
      final a = await DesktopDraft.open(storage, _chat);
      a.text = 'private to 18';
      await storage.saveAccount(id: 180, kind: 'web', token: 'other-test');
      final b = await DesktopDraft.open(storage, _other);
      expect(b.text, isEmpty);
      expect((await DesktopDraft.open(storage, _chat)).text, isEmpty);
      a.text = 'stale edit';
      b.text = 'private to 180';
      await storage.selectAccount(18, expected: 180);
      expect((await DesktopDraft.open(storage, _chat)).text, 'private to 18');
      final logout = storage.wipe();
      a.text = 'late callback';
      await logout;
      await storage.selectAccount(180, expected: null);
      expect((await DesktopDraft.open(storage, _other)).text, 'private to 180');
      await storage.saveAccount(id: 18, kind: 'web', token: 'new-test');
      expect((await DesktopDraft.open(storage, _chat)).text, isEmpty);
    },
  );

  test('Keeping chat passwords does not keep drafts or login tokens', () async {
    final storage = await _login();
    final draft = await DesktopDraft.open(storage, _chat);
    draft.text = 'temporary draft';
    await draft.settled;
    await storage.writeDarkPassword(_peer, 'remembered');
    await storage.wipe(keepDarkPasswordsFor: 18);
    expect(await storage.readToken(), isNull);
    expect(await storage.readDarkPassword(_peer), 'remembered');
    expect(_directory.listSync(recursive: true).whereType<File>(), isEmpty);
    await storage.saveAccount(id: 18, kind: 'web', token: 'new-test');
    expect((await DesktopDraft.open(storage, _chat)).text, isEmpty);
  });

  test(
    'Enabling protection erases the draft and retires the old editor',
    () async {
      final storage = await _login();
      final chat = await _open(storage);
      final draft = chat.desktopDraft!;
      draft.text = 'ordinary';
      expect((await DesktopDraft.open(storage, _chat)).text, 'ordinary');
      await chat.configure(chat.revision, 'test-only');
      expect(chat.desktopDraft, isNull);
      expect((await _open(storage)).desktopDraft, isNull);
      expect((await _backend.readAll()).values, isNot(contains('ordinary')));
      expect(_directory.listSync(recursive: true).whereType<File>(), isEmpty);
      await chat.configure(chat.revision, null);
      expect(chat.desktopDraft!.text, isEmpty);
      draft.text = 'late callback';
      expect((await DesktopDraft.open(storage, _chat)).text, isEmpty);
    },
  );

  testWidgets(
    'Send keeps newer edits and clears only the sent draft',
    (t) async {
      final draft = DesktopDraft();
      draft.text = 'first';
      final finish = Completer<void>();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatInput(desktopDraft: draft, onSend: (_) => finish.future),
          ),
        ),
      );
      expect(find.text('first'), findsOneWidget);
      await t.tap(find.byIcon(Icons.send));
      await t.enterText(find.byType(TextField), 'second');
      finish.complete();
      await t.pump();
      expect(draft.text, 'second');
      await t.tap(find.byIcon(Icons.send));
      await t.pump();
      expect(draft.text, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'A protected editor never restores or stores text',
    (t) async {
      final draft = DesktopDraft();
      draft.text = 'ordinary';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatInput(
              protected: true,
              desktopDraft: draft,
              onSend: (_) async {},
            ),
          ),
        ),
      );
      expect(find.text('ordinary'), findsNothing);
      await t.enterText(find.byType(TextField), 'secret');
      await t.pump();
      expect(draft.text, 'ordinary');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
