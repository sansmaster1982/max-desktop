import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/ui/widgets/dark_reader.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String> getTemporaryPath() async => root.path;
}

class _Dark extends ChangeNotifier implements DarkChat {
  _Dark(this.file);
  final RevealedFile file;
  @override
  final revision = Object();
  @override
  bool get unlocked => true;
  @override
  bool get writable => true;
  @override
  bool current(Object revision) => revision == this.revision;
  @override
  int? voiceDuration(String? name) => null;
  @override
  Future<RevealedFile> openFile(
    String path,
    Object revision, {
    String? password,
  }) async => file;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

void _background(WidgetTester tester) {
  final change = tester.binding.handleAppLifecycleStateChanged;
  change(AppLifecycleState.inactive);
  change(AppLifecycleState.hidden);
  change(AppLifecycleState.paused);
  change(AppLifecycleState.hidden);
  change(AppLifecycleState.inactive);
  change(AppLifecycleState.resumed);
}

void main() {
  const android = TargetPlatformVariant({TargetPlatform.android});
  const gallery = MethodChannel('maxim/attachment_actions');
  const picker = MethodChannel('maxim/attachment_export');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory root;
  late PathProviderPlatform oldPaths;
  late List<MethodCall> calls;
  late List<int> contents;
  late Uint8List photo;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dark-reader-test-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root);
    calls = [];
    photo = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM'
      '/////w8AH+4F+7C4l8kAAAAASUVORK5CYII=',
    );
    messenger.setMockMethodCallHandler(gallery, (call) async {
      calls.add(call);
      contents =
          File((call.arguments as Map)['path'] as String).readAsBytesSync();
      return true;
    });
    messenger.setMockMethodCallHandler(picker, (call) async {
      calls.add(call);
      return false;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(gallery, null);
    messenger.setMockMethodCallHandler(picker, null);
    PathProviderPlatform.instance = oldPaths;
    root.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester, RevealedFile file) async {
    final input = File(p.join(root.path, 'test.darkm'))..writeAsBytesSync([1]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: DarkAttachment(
              attach: MaxAttach(
                type: MaxAttachType.file,
                fileName: 'test.darkm',
                localPath: input.path,
              ),
              dark: _Dark(file),
              chatId: 1,
              messageId: 2,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть .darkm'));
    await _until(tester, () => find.text(file.name).evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('Photo zoom uses memory only until confirmed gallery copy', (
    tester,
  ) async {
    final original = photo.toList();
    await open(tester, (name: 'photo.png', data: photo));
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('Скачать')),
      findsOneWidget,
    );
    await tester.tap(find.text('Скачать'));
    await tester.pumpAndSettle();
    expect(find.text('Сохранить без шифрования?'), findsOneWidget);
    expect(find.text('Выбрать папку'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(root.listSync(), hasLength(1));
    await tester.tap(find.text('Скачать'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить в галерею'));
    await _until(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(root.listSync(), hasLength(1));
    expect(calls.single.method, 'saveToGallery');
    expect((calls.single.arguments as Map)['mimeType'], 'image/png');
    expect(contents, original);
    expect(photo, everyElement(0));
    expect(
      find.text('Копия сохранена в галерее без шифрования.'),
      findsOneWidget,
    );
    expect(find.byType(InteractiveViewer), findsNothing);
  }, variant: android);

  testWidgets(
    'Backgrounding clears the image without exporting or reopening',
    (tester) async {
      await open(tester, (name: 'photo.png', data: photo));
      _background(tester);
      expect(photo, everyElement(0));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsNothing);
      expect(find.text('Скачать'), findsNothing);
      expect(calls, isEmpty);
      expect(root.listSync(), hasLength(1));
    },
    variant: android,
  );

  testWidgets('Documents use the system picker without gallery access', (
    tester,
  ) async {
    final bytes = Uint8List.fromList(utf8.encode('test document'));
    await open(tester, (name: 'file.txt', data: bytes));
    await tester.tap(find.text('Сохранить копию'));
    await tester.pumpAndSettle();
    expect(find.text('Сохранить без шифрования?'), findsOneWidget);
    expect(find.text('Сохранить в галерею'), findsNothing);
    await tester.tap(find.text('Выбрать папку'));
    await _until(
      tester,
      () =>
          calls.isNotEmpty && find.text('test document').evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    expect(root.listSync(), hasLength(1));
    expect(calls.single.method, 'save');
    expect(find.text('test document'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(bytes, everyElement(0));
  }, variant: android);

  testWidgets('A late gallery failure cannot start a picker after pause', (
    tester,
  ) async {
    final result = Completer<bool>();
    messenger.setMockMethodCallHandler(gallery, (call) async {
      calls.add(call);
      return result.future;
    });
    await open(tester, (name: 'photo.png', data: photo));
    await tester.tap(find.text('Скачать'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить в галерею'));
    await _until(tester, () => calls.isNotEmpty);
    _background(tester);
    result.complete(false);
    await _until(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(root.listSync(), hasLength(1));
    expect(calls.single.method, 'saveToGallery');
    expect(photo, everyElement(0));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(InteractiveViewer), findsNothing);
  }, variant: android);

  for (final saved in [true, false]) {
    testWidgets(
      'Video picker after pause closes the reader (saved: $saved)',
      (tester) async {
        final result = Completer<bool>();
        messenger.setMockMethodCallHandler(gallery, (call) async {
          calls.add(call);
          return false;
        });
        messenger.setMockMethodCallHandler(picker, (call) async {
          calls.add(call);
          return result.future;
        });
        final video = Uint8List.fromList([
          0,
          0,
          0,
          24,
          ...'ftypisom'.codeUnits,
        ]);
        await open(tester, (name: 'clip.mp4', data: video));
        await tester.tap(find.text('Скачать'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(saved ? 'Сохранить в галерею' : 'Выбрать папку'),
        );
        await _until(
          tester,
          () => calls.isNotEmpty && calls.last.method == 'save',
        );
        if (saved) {
          expect(calls.first.method, 'saveToGallery');
          expect((calls.first.arguments as Map)['mimeType'], 'video/mp4');
        } else {
          expect(calls, hasLength(1));
        }
        _background(tester);
        expect(video, everyElement(0));
        result.complete(saved);
        await _until(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
        await tester.pumpAndSettle();
        expect(root.listSync(), hasLength(1));
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Просмотр заблокирован.'), findsNothing);
        expect(
          find.text('Копия сохранена без шифрования.'),
          saved ? findsOneWidget : findsNothing,
        );
      },
      variant: android,
    );
  }
}
