import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/ui/widgets/attach_picker.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';

XFile _file(String name, [int size = 123]) =>
    XFile.fromData(Uint8List(0), path: name, length: size);

void main() {
  List<UploadInput>? result;

  Future<void> open(
    WidgetTester tester,
    AttachmentSelector select, {
    bool protected = false,
    bool camera = false,
  }) async {
    result = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder:
                (context) => TextButton(
                  onPressed: () async {
                    result = await AttachPicker.show(
                      context,
                      protected: protected,
                      camera: camera,
                      pick: select,
                    );
                  },
                  child: const Text('Выбор'),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Выбор'));
    await tester.pumpAndSettle();
  }

  Future<void> fileMenu(WidgetTester tester) async {
    await tester.tap(find.text('Файл'));
    await tester.pumpAndSettle();
    expect(find.text('Из галереи'), findsOneWidget);
    expect(find.text('Открыть файловый менеджер'), findsOneWidget);
    expect(find.text('Отменить'), findsOneWidget);
  }

  Future<void> chooseDocuments(WidgetTester tester) async {
    await fileMenu(tester);
    await tester.tap(find.text('Открыть файловый менеджер'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Only the reviewed documents leave the sheet, including images and music',
    (tester) async {
      await open(tester, (source) async {
        expect(source, AttachSource.file);
        return [
          _file('sample.mp3'),
          _file('skip.pdf'),
          _file('picture.jpg', 1536),
        ];
      });
      final positions = [
        for (final title in ['Галерея', 'Файл', 'Снять фото', 'Снять видео'])
          tester.getCenter(find.text(title)).dx,
      ];
      expect(positions, orderedEquals([...positions]..sort()));
      await chooseDocuments(tester);
      expect(result, isNull);
      expect(find.text('1,5 КБ'), findsOneWidget);
      await tester.tap(find.byTooltip('Убрать skip.pdf'));
      await tester.pumpAndSettle();
      expect(find.text('skip.pdf'), findsNothing);
      expect(result, isNull);
      await tester.tap(find.text('Отправить (2)'));
      await tester.pumpAndSettle();
      expect(result!.map((input) => input.fileName), [
        'sample.mp3',
        'picture.jpg',
      ]);
      expect(
        result!.map((input) => input.type),
        everyElement(MaxAttachType.file),
      );
      expect(result!.last.mimeType, 'image/jpeg');
    },
  );

  testWidgets(
    'File from gallery preserves paths and sends as FILE after review',
    (tester) async {
      await open(tester, (source) async {
        expect(source, AttachSource.gallery);
        return [_file('original.jpg'), _file('movie.mp4')];
      });
      await fileMenu(tester);
      await tester.tap(find.text('Из галереи'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.text('original.jpg'), findsOneWidget);
      expect(find.text('movie.mp4'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      await tester.tap(find.text('Отправить (2)'));
      await tester.pumpAndSettle();
      expect(result!.map((i) => i.type), everyElement(MaxAttachType.file));
      expect(result!.map((i) => i.path), ['original.jpg', 'movie.mp4']);
      expect(result!.map((i) => i.mimeType), ['image/jpeg', 'video/mp4']);
    },
  );

  testWidgets(
    'Cancel and back close only the source choice without opening storage',
    (tester) async {
      var opens = 0;
      await open(tester, (_) async {
        opens++;
        return [];
      });
      await fileMenu(tester);
      await tester.tap(find.text('Отменить'));
      await tester.pumpAndSettle();
      await fileMenu(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(opens, 0);
      expect(result, isNull);
      expect(find.text('Из галереи'), findsNothing);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(result, isEmpty);
    },
  );

  testWidgets('Protected gallery documents keep Dark Message size guards', (
    tester,
  ) async {
    await open(
      tester,
      (_) async => [
        _file('movie.mp4', DarkMessage.maxFileBytes + 1),
        _file('short.mp4'),
      ],
      protected: true,
    );
    await fileMenu(tester);
    await tester.tap(find.text('Из галереи'));
    await tester.pumpAndSettle();
    expect(find.textContaining('64 МБ'), findsOneWidget);
    expect(result, isNull);
    await tester.tap(find.byTooltip('Убрать movie.mp4'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Зашифровать и отправить'));
    await tester.pumpAndSettle();
    expect(result!.single.type, MaxAttachType.file);
    expect(result!.single.fileName, 'short.mp4');
  });

  testWidgets('Gallery video stays a video and requires send confirmation', (
    tester,
  ) async {
    await open(tester, (source) async {
      expect(source, AttachSource.gallery);
      return [_file('movie.mp4')];
    });
    await tester.tap(find.text('Галерея'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.tap(find.text('Отправить (1)'));
    await tester.pumpAndSettle();
    expect(result!.single.type, MaxAttachType.video);
  });

  testWidgets('Camera cancellation and closing a preview do not submit', (
    tester,
  ) async {
    await open(tester, (source) async {
      expect(source, AttachSource.photo);
      return [];
    }, camera: true);
    expect(result, isEmpty);
    await open(tester, (_) async => [_file('record.mp4')]);
    await tester.tap(find.text('Снять видео'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(result, isEmpty);
  });

  testWidgets(
    'Dark Message blocks a large file on a narrow phone until removed',
    (tester) async {
      tester.view.physicalSize = const Size(320, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(
        tester,
        (_) async => [
          _file('big.pdf', DarkMessage.maxFileBytes + 1),
          _file('small.darkm'),
        ],
        protected: true,
      );
      await chooseDocuments(tester);
      expect(find.textContaining('64 МБ'), findsOneWidget);
      await tester.tap(find.text('Зашифровать и отправить'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      await tester.tap(find.byTooltip('Убрать big.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Зашифровать и отправить'));
      await tester.pumpAndSettle();
      expect(result!.single.fileName, 'small.darkm');
      expect(result!.single.mimeType, 'application/octet-stream');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Failed selection never exposes a private path or forwards a partial batch',
    (tester) async {
      var calls = 0;
      await open(tester, (_) async {
        if (calls++ == 0) throw Exception('/private/secret');
        return [_file('safe.txt'), _file('')];
      });
      for (var attempt = 0; attempt < 2; attempt++) {
        await chooseDocuments(tester);
        expect(find.textContaining('Не удалось'), findsOneWidget);
        expect(find.textContaining('secret'), findsNothing);
        expect(find.text('safe.txt'), findsNothing);
        expect(result, isNull);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(result, isEmpty);
    },
  );

  testWidgets('Late picker response cannot send or pop the chat', (
    tester,
  ) async {
    final pending = Completer<List<XFile>>();
    var opens = 0;
    await open(tester, (_) {
      opens++;
      return pending.future;
    });
    await fileMenu(tester);
    final position = tester.getCenter(find.text('Открыть файловый менеджер'));
    // The second tap falls on the barrier during the closing animation.
    await tester.tapAt(position);
    await tester.tapAt(position);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opens, 1);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    pending.complete([_file('late.txt')]);
    await tester.pumpAndSettle();
    expect(result, isEmpty);
    expect(find.text('Выбор'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Composer preserves local draft and inserts emoji at cursor', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 60,
            child: ChatInput(
              onSend: (_) async => fail('Unexpected text'),
              onAttach: (_) async => fail('Unexpected attachment'),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    expect(
      tester.getCenter(field).dx,
      lessThan(tester.getCenter(find.byTooltip('Прикрепить')).dx),
    );
    expect(find.byTooltip('Снять фото'), findsOneWidget);
    await tester.enterText(field, 'тест');
    await tester.pump();
    expect(find.byTooltip('Снять фото'), findsNothing);
    await tester.tap(find.byTooltip('Прикрепить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(controller.text, 'тест');
    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
    await tester.tap(find.byTooltip('Эмодзи'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('😀'));
    await tester.pumpAndSettle();
    expect(controller.text, 'т😀т');
    expect(controller.selection.baseOffset, 3);
  });
}
