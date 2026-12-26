import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:maxim_messenger/core/attachment_name.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/ui/widgets/attach_picker.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:maxim_messenger/ui/widgets/windows_attachment_save.dart';
import 'package:maxim_messenger/ui/widgets/windows_voice.dart';
import 'package:path/path.dart' as p;

void main() {
  test('Recognize voice and video containers and reject renamed playlists', () {
    String? suffix(String signature, {bool audio = true}) => windowsMediaSuffix(
      signature.padRight(12, '\x00').codeUnits,
      audio: audio,
    );
    expect(suffix('OggS'), '.ogg');
    expect(suffix('\xff\xf1'), '.aac');
    expect(suffix('\xff\xfb'), '.mp3');
    expect(suffix('....ftypisom', audio: false), '.mp4');
    expect(suffix('....ftypM4A '), '.m4a');
    expect(suffix('#EXTM3U\nhttps://other.invalid/stream'), isNull);
    expect(suffix('[playlist]'), isNull);
    expect(suffix('<html>'), isNull);
  });

  test('Hostile names cannot set a path, device, stream or bidi override', () {
    expect(attachmentName(r'..\dir/тест.txt'), 'тест.txt');
    expect(attachmentName('a:b?.txt...'), 'a_b_.txt');
    expect(attachmentName('aux.txt'), '_aux.txt');
    expect(attachmentName('LPT9 .log'), '_LPT9 .log');
    expect(attachmentName('..'), 'file');
    expect(attachmentName('x\u202ey'), 'x_y');
    final long = attachmentName('${'😀' * 128}.darkm');
    expect(long.length, lessThanOrEqualTo(100));
    expect(long, endsWith('.darkm'));
    expect(long.runes, isNot(contains(0xfffd)));
  });

  test(
    'Save dialog cancellation and account changes keep old content',
    () async {
      final root = await Directory.systemTemp.createTemp('maxim-save-test-');
      addTearDown(() => root.delete(recursive: true));
      final dest = await File(
        p.join(root.path, 'copy'),
      ).writeAsString('original');
      for (final cancel in [true, false]) {
        var active = true;
        final saved = await saveWindowsAttachment(
          name: r'folder\test.txt',
          bytes: Uint8List.fromList([1, 2, 3]),
          current: () => active,
          choose: (name) async {
            expect(name, 'test.txt');
            if (cancel) return null;
            active = false;
            return dest.path;
          },
        );
        expect(saved, isFalse);
        expect(await dest.readAsString(), 'original');
      }
      expect(root.listSync(), hasLength(1));
    },
  );

  test('File and in-memory exports write only to the selected path', () async {
    final root = await Directory.systemTemp.createTemp('maxim-save-test-');
    addTearDown(() => root.delete(recursive: true));
    final source = await File(
      p.join(root.path, 'source'),
    ).writeAsString('test');
    final target = File(p.join(root.path, 'тест.txt'));
    Future<bool> save({File? file, Uint8List? bytes}) => saveWindowsAttachment(
      name: 'x',
      source: file,
      bytes: bytes,
      current: () => true,
      choose: (_) async => target.path,
    );
    expect(await save(file: source), isTrue);
    expect(await target.readAsString(), 'test');
    expect(await save(bytes: Uint8List.fromList([1, 2])), isTrue);
    expect(await target.readAsBytes(), [1, 2]);
    await source.delete();
    await expectLater(save(file: source), throwsA(isA<FileSystemException>()));
    expect(await target.readAsBytes(), [1, 2]);
    expect(root.listSync(), hasLength(1));
  });

  test(
    'Windows rejects and clears truncated PCM before invoking native code',
    () async {
      final invalid = Uint8List.fromList([1, 2, 3]);
      await expectLater(encodeWindowsVoice(invalid), throwsFormatException);
      expect(invalid, [0, 0, 0]);
    },
  );

  testWidgets(
    'Windows offers two sources, preserving explicit FILE delivery',
    (tester) async {
      List<UploadInput>? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => TextButton(
                    onPressed: () async {
                      selected = await AttachPicker.show(
                        context,
                        pick: (source) async {
                          expect(source, AttachSource.file);
                          return [
                            XFile.fromData(
                              Uint8List(2),
                              path: 'demo.png',
                              length: 2,
                            ),
                          ];
                        },
                      );
                    },
                    child: const Text('pick'),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();
      expect(find.text('Галерея'), findsOneWidget);
      expect(find.text('Снять фото'), findsNothing);
      expect(find.text('Снять видео'), findsNothing);
      await tester.tap(find.text('Файл'));
      await tester.pumpAndSettle();
      expect(selected, isNull);
      await tester.tap(find.text('Отправить (1)'));
      await tester.pumpAndSettle();
      expect(selected!.single.type, MaxAttachType.file);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
