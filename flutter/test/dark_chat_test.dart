import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';
import 'package:maxim_messenger/ui/widgets/dark_chat_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const phrase = ' общий ключ ';
  const binding = 'maxim_dm_v1_42_peer_77';
  const storage = FlutterSecureStorage();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> neverSend(String text, List<UploadInput> files) async =>
      fail('A blocked request reached the repository');
  final blocked = throwsA(isA<DarkChatError>());

  test(
    'Account changes, invalid settings and stale revisions block sending',
    () async {
      var owner = binding;
      final dark = DarkChat(binding: () async => owner);
      addTearDown(dark.dispose);
      final old = dark.revision;
      await dark.ready;
      expect(dark.writable, isTrue);
      await expectLater(
        dark.dispatch(revision: old, text: 'secret', deliver: neverSend),
        blocked,
      );
      await dark.dispatch(
        revision: dark.revision,
        text: 'ordinary',
        deliver: (text, files) async {
          expect(text, 'ordinary');
          expect(files, isEmpty);
        },
      );
      owner = 'another account';
      await expectLater(
        dark.dispatch(
          revision: dark.revision,
          text: 'secret',
          deliver: neverSend,
        ),
        blocked,
      );
      expect(dark.failed, isTrue);
      await storage.write(key: binding, value: 'bad verifier');
      final corrupt = DarkChat(binding: () async => binding);
      addTearDown(corrupt.dispose);
      await corrupt.ready;
      expect(corrupt.writable, isFalse);
      expect(corrupt.failed, isTrue);
    },
  );

  test(
    'Protected text, lock, restart, isolation and password verification',
    () async {
      final dark = DarkChat(binding: () async => binding);
      addTearDown(dark.dispose);
      await dark.ready;
      await dark.configure(dark.revision, phrase);
      expect(dark.unlocked, isTrue);
      expect((await storage.read(key: binding))!, isNot(contains(phrase)));
      final revision = dark.revision;
      await expectLater(
        dark.dispatch(
          revision: revision,
          text: 'reply',
          ordinaryOnly: true,
          deliver: neverSend,
        ),
        blocked,
      );
      await expectLater(
        dark.dispatch(revision: revision, text: 'ф' * 1600, deliver: neverSend),
        blocked,
      );
      const plain = 'Секретная переписка';
      String? packet;
      await dark.dispatch(
        revision: revision,
        text: plain,
        deliver: (body, files) async {
          expect(files, isEmpty);
          expect(body, isNot(contains(plain)));
          expect(darkMessagePreview(body), '🔒 Dark Message');
          packet = body;
        },
      );
      expect(await dark.reveal(packet!, revision, () => true), plain);
      dark.lock();
      expect(dark.writable, isFalse);
      expect(await dark.reveal(packet!, revision, () => true), isNull);
      await expectLater(dark.configure(dark.revision, null), blocked);
      await expectLater(
        dark.dispatch(revision: dark.revision, text: plain, deliver: neverSend),
        blocked,
      );
      final resumed = DarkChat(binding: () async => binding);
      addTearDown(resumed.dispose);
      await resumed.ready;
      expect(resumed.enabled, isTrue);
      expect(resumed.unlocked, isFalse);
      await expectLater(
        resumed.configure(resumed.revision, phrase.trim()),
        blocked,
      );
      expect(resumed.writable, isFalse);
      await resumed.configure(resumed.revision, phrase);
      expect(resumed.unlocked, isTrue);
      final other = DarkChat(binding: () async => 'maxim_dm_v1_42_chat_21');
      addTearDown(other.dispose);
      await other.ready;
      expect(other.enabled, isFalse);
      final old = resumed.revision;
      await resumed.configure(old, null);
      expect(resumed.enabled, isFalse);
      await expectLater(
        resumed.dispatch(revision: old, text: plain, deliver: neverSend),
        blocked,
      );
      expect(await storage.read(key: binding), isNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Files reach the repository as anonymous validated envelopes only',
    () async {
      final tmp = await Directory.systemTemp.createTemp('maxim-dm-test-');
      addTearDown(() => tmp.delete(recursive: true));
      final dark = DarkChat(
        binding: () async => binding,
        cache: () async => tmp,
      );
      addTearDown(dark.dispose);
      await dark.ready;
      await dark.configure(dark.revision, phrase);
      final source = File('${tmp.path}${Platform.pathSeparator}private.png');
      await source.writeAsBytes([1, 2, 3, 4]);
      final file = UploadInput.fromPath(source.path);
      await expectLater(
        dark.dispatch(
          revision: dark.revision,
          text: 'caption',
          inputs: [file],
          deliver: neverSend,
        ),
        blocked,
      );
      final fake = File('${source.path}.darkm');
      await fake.writeAsString('plaintext');
      await expectLater(
        dark.dispatch(
          revision: dark.revision,
          text: '',
          inputs: [UploadInput.fromPath(fake.path)],
          deliver: neverSend,
        ),
        blocked,
      );
      late UploadInput encrypted;
      await dark.dispatch(
        revision: dark.revision,
        text: '',
        inputs: [file],
        deliver: (text, files) async {
          expect(text, isEmpty);
          encrypted = files.single;
          expect(encrypted.type, MaxAttachType.file);
          expect(encrypted.mimeType, 'application/octet-stream');
          expect(encrypted.fileName, endsWith('.darkm'));
          expect(encrypted.path, isNot(contains('private')));
          expect(encrypted.width, isNull);
          expect(encrypted.durationMs, isNull);
        },
      );
      final result = await dark.openFile(encrypted.path, dark.revision);
      expect(result.name, 'private.png');
      expect(result.data, [1, 2, 3, 4]);
      await dark.dispatch(
        revision: dark.revision,
        text: '',
        inputs: [encrypted],
        deliver: (_, files) async {
          expect(files.single.fileName, isNot(encrypted.fileName));
          expect(
            await File(files.single.path).readAsBytes(),
            await File(encrypted.path).readAsBytes(),
          );
        },
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets('A mode change discards drafts and locks both send buttons', (
    tester,
  ) async {
    Widget ui(Object revision, {bool enabled = true}) => MaterialApp(
      home: Scaffold(
        body: ChatInput(
          key: ObjectKey(revision),
          protected: true,
          enabled: enabled,
          onSend: (_) async => fail('Unexpected send'),
          onAttach: (_) async => fail('Unexpected attachment'),
        ),
      ),
    );
    await tester.pumpWidget(ui(Object()));
    await tester.enterText(find.byType(TextField), 'private draft');
    expect(
      tester
          .widget<TextField>(find.byType(TextField))
          .enableIMEPersonalizedLearning,
      isFalse,
    );
    await tester.pumpWidget(ui(Object(), enabled: false));
    expect(find.text('private draft'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
  });

  testWidgets(
    'Group switch asks for matching passwords without enabling prematurely',
    (tester) async {
      final dark = DarkChat(binding: () async => binding);
      addTearDown(dark.dispose);
      await dark.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DarkChatBar(
              dark: dark,
              chat: const MaxChat(id: 9, title: 'Проект', isGroup: true),
              retry: () {},
            ),
          ),
        ),
      );
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.text('Группа · Проект'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'pass');
      await tester.enterText(find.byType(TextField).last, 'different');
      await tester.tap(find.text('Включить'));
      await tester.pumpAndSettle();
      expect(find.text('Пароли не совпадают.'), findsOneWidget);
      expect(dark.enabled, isFalse);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
    },
  );
}
