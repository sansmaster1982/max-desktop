import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_attachment.dart';
import 'package:maxim_messenger/ui/demo/demo_attachment_view.dart';
import 'package:maxim_messenger/ui/demo/demo_chat.dart';
import 'package:maxim_messenger/ui/demo/demo_profile.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';
import 'package:path/path.dart' as p;

DemoAttachment sample() => DemoAttachment.file(
  'C:\\personal\\ex\u202eample.txt',
  utf8.encode('Test preview'),
);

Future<void> showChat(
  WidgetTester t,
  DemoProfile profile, {
  required Future<DemoAttachment?> Function() pick,
  bool sendOnEnter = true,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 568);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
      home: DemoChatScreen(
        profile: profile,
        chat: profile.chats.first,
        sendOnEnter: sendOnEnter,
        pickAttachment: pick,
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  const attach = Key('demoAttach');
  const compose = Key('demoComposer');
  const close = Key('demoPreviewClose');
  const sendFile = Key('demoPreviewSend');

  test(
    'Read only a bounded local copy and clean only picker imports',
    () async {
      final root = await Directory.systemTemp.createTemp('demo-picker-test-');
      final android = await Directory(
        p.join(root.path, 'file_picker', '1788201600000'),
      ).create(recursive: true);
      final source = await File(
        p.join(root.path, 'original.txt'),
      ).writeAsString('example');
      final copy = await source.copy(p.join(android.path, 'file.txt'));
      final ios = await Directory(p.join(root.path, 'tmp')).create();
      final imported = await source.copy(p.join(ios.path, 'file.txt'));
      final item = await readDemoFile(copy, 'file.txt', 7);
      expect(item.textPreview, 'example');
      await removeDemoImport(copy, root, android: true);
      await removeDemoImport(imported, ios, android: false);
      await removeDemoImport(source, root, android: true);
      await removeDemoImport(source, ios, android: false);
      expect(await android.exists(), isFalse);
      expect(await imported.exists(), isFalse);
      expect(await source.readAsString(), 'example');
      expect(item.textPreview, 'example');
      item.dispose();
      expect(item.bytes, everyElement(0));
      await expectLater(
        readDemoFile(source, 'file.txt', 6),
        throwsFormatException,
      );
      for (final size in [0, DemoAttachment.maxBytes + 1]) {
        await expectLater(
          readDemoFile(source, 'file.txt', size),
          throwsA(isA<DemoAttachmentError>()),
        );
      }
      await source.delete();
      await ios.delete();
      await android.parent.delete();
      await root.delete();
    },
  );

  test(
    'Attachments stay in one visit, including forwards, with no transport attachment',
    () async {
      final profile = DemoProfile();
      final other = DemoProfile();
      addTearDown(other.dispose);
      final source = profile.chats.first;
      final target = profile.chats[1];
      final item = sample();
      final last = source.messages.last;
      expect(profile.sendAttachment(source, item, replyTo: last), isTrue);
      final message = source.messages.last;
      expect(message.attaches, isEmpty);
      expect(message.replyToId, last.id);
      expect(message.text, 'example.txt');
      expect(profile.attachmentFor(message), same(item));
      expect(other.attachmentFor(message), isNull);
      expect(profile.sendAttachment(other.chats.first, item), isFalse);
      await profile.edit(source, message, 'rename');
      expect(source.messages.last.text, 'example.txt');
      final count = target.messages.length;
      profile.setProtected(target, true);
      expect(profile.sendAttachment(target, item), isFalse);
      await profile.forward(target, message);
      expect(target.messages.length, count);
      profile.setProtected(target, false);
      profile.setProtected(source, true);
      expect(source.preview, '🔒 Dark Message');
      expect(profile.attachmentFor(message), isNull);
      expect(profile.display(message).text, isNot(contains('example.txt')));
      await profile.forward(target, message);
      expect(target.messages.length, count);
      profile.setProtected(source, false);
      await profile.send(source, 'Reply to file', replyTo: message);
      expect(source.messages.last.replyToPreview, 'Файл');
      await profile.forward(target, message);
      expect(profile.attachmentFor(target.messages.last), same(item));
      profile.dispose();
      expect(item.bytes, everyElement(0));
      expect(profile.attachmentFor(message), isNull);
      expect(profile.sendAttachment(source, item), isFalse);
    },
  );

  test(
    'Binary content stays opaque and repeated forwards share the session allowance',
    () async {
      final profile = DemoProfile();
      addTearDown(profile.dispose);
      final source = profile.chats.first;
      final target = profile.chats[1];
      for (var i = 0; i < 3; i++) {
        final item = DemoAttachment.file(
          'data.pdf',
          Uint8List(DemoAttachment.maxBytes),
        );
        expect(item.textPreview, isNull);
        expect(profile.sendAttachment(source, item), isTrue);
      }
      expect(
        () => profile.sendAttachment(source, sample()),
        throwsA(isA<DemoAttachmentError>()),
      );
      await profile.forward(target, source.messages.last);
      expect(target.preview, 'data.pdf');
    },
  );

  testWidgets(
    'Preview decodes an image by content with no global image cache',
    (t) async {
      final profile = DemoProfile();
      addTearDown(profile.dispose);
      final image = DemoAttachment.file(
        'photo.bin',
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM'
          '/////w8AH+4F+7C4l8kAAAAASUVORK5CYII=',
        ),
      );
      expect(image.isImage, isTrue);
      await showChat(t, profile, pick: () async => image);
      await t.tap(find.byKey(attach));
      await t.pump();
      final photo = find.descendant(
        of: find.byKey(const Key('demoPreview')),
        matching: find.byType(RawImage),
      );
      for (int i = 0; i < 80 && photo.evaluate().isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 10));
      }
      await t.pumpAndSettle();
      expect(t.widget<RawImage>(photo).image!.width, 2);
      await t.ensureVisible(find.byKey(close));
      await t.tap(find.byKey(close));
      await t.pumpAndSettle();
      expect(image.bytes, everyElement(0));
    },
  );

  testWidgets(
    'Preview and cancel clear the copy, confirm and reopen work with large text',
    (t) async {
      final profile = DemoProfile();
      addTearDown(profile.dispose);
      final chat = profile.chats.first;
      final count = chat.messages.length;
      var item = sample();
      await showChat(t, profile, pick: () async => item);
      await t.tap(find.byKey(attach));
      await t.pumpAndSettle();
      expect(find.text('Test preview'), findsOneWidget);
      expect(chat.messages.length, count);
      await t.ensureVisible(find.byKey(close));
      await t.tap(find.byKey(close));
      await t.pumpAndSettle();
      expect(item.bytes, everyElement(0));
      expect(chat.messages.length, count);
      item = sample();
      await t.enterText(find.byKey(compose), 'Draft');
      await t.tap(find.byKey(attach));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(sendFile));
      await t.tap(find.byKey(sendFile));
      await t.pumpAndSettle();
      expect(chat.messages.length, count + 1);
      expect(find.text('Draft'), findsOneWidget);
      expect(find.byType(DemoAttachmentBubble), findsOneWidget);
      await t.tap(find.byType(DemoAttachmentBubble));
      await t.pumpAndSettle();
      expect(find.text('Test preview'), findsOneWidget);
      expect(find.byKey(sendFile), findsNothing);
      await t.ensureVisible(find.byKey(close));
      await t.tap(find.byKey(close));
      await t.pumpAndSettle();
      profile.setProtected(chat, true);
      await t.pumpAndSettle();
      expect(find.byKey(attach), findsNothing);
      expect(find.byKey(const Key('demoMic')), findsNothing);
      expect(find.byType(DemoAttachmentBubble), findsNothing);
      expect(find.text('example.txt'), findsNothing);
    },
  );

  testWidgets('A late picker result is discarded when the chat has gone', (
    t,
  ) async {
    final profile = DemoProfile();
    final picked = Completer<DemoAttachment?>();
    final item = sample();
    await showChat(t, profile, pick: () => picked.future);
    await t.tap(find.byKey(attach));
    await t.pumpWidget(const SizedBox.shrink());
    profile.dispose();
    picked.complete(item);
    await t.pumpAndSettle();
    expect(item.bytes, everyElement(0));
    expect(profile.chats, isEmpty);
  });

  testWidgets('Newline mode keeps multiline text until Send is tapped', (
    t,
  ) async {
    final profile = DemoProfile();
    addTearDown(profile.dispose);
    await showChat(t, profile, pick: () async => null, sendOnEnter: false);
    final field = t.widget<TextField>(find.byKey(compose));
    expect(field.textInputAction, TextInputAction.newline);
    expect(field.onSubmitted, isNull);
    expect(field.maxLines, greaterThan(1));
    final count = profile.chats.first.messages.length;
    await t.enterText(find.byKey(compose), 'One\nTwo');
    await t.pumpAndSettle();
    expect(profile.chats.first.messages.length, count);
    await t.tap(find.byKey(const Key('demoSend')));
    await t.pumpAndSettle();
    expect(profile.chats.first.preview, 'One\nTwo');
  });
}
