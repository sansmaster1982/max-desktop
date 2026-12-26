import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';
import 'package:maxim_messenger/ui/screens/forward_picker_screen.dart';
import 'package:maxim_messenger/ui/widgets/chat_input.dart';
import 'package:path/path.dart' as p;
// Use the installed plugin's test interface instead of native disk locations.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Cache extends PathProviderPlatform {
  _Cache(this.folder);
  final Directory folder;
  @override
  Future<String> getTemporaryPath() async => folder.path;
}

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 18;
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 42, title: 'Семья', isGroup: true),
    MaxChat(id: 22, title: 'Встречи', isGroup: true),
  ];
}

class _History extends ChatHistoryController {
  _History(this.folder, this.relay, this.targets);
  final List<int>? targets;
  late int destination;
  final String folder;
  final List<UploadInput> relay;
  @override
  Future<List<MaxMessage>> build(int chatId) async {
    destination = chatId;
    if (targets != null) {
      return [
        MaxMessage(
          id: 87,
          chatId: chatId,
          timeMs: 20000,
          text: 'Подпись исходного видео',
          direction: MessageDirection.incoming,
          attaches: [
            MaxAttach(
              type: MaxAttachType.video,
              fileName: 'sample.mp4',
              durationMs: 2000,
              localPath: p.join(folder, 'sample.mp4'),
            ),
          ],
        ),
      ];
    }
    return [
      for (final (i, names)
          in [
            ['first.txt', 'second.pdf'],
            ['third.docx'],
            ['locked.darkm'],
          ].indexed)
        MaxMessage(
          id: 50 + i,
          chatId: chatId,
          text: '',
          timeMs: 10000 + i,
          direction: MessageDirection.incoming,
          attaches: [
            for (final name in names)
              MaxAttach(
                type: MaxAttachType.file,
                localPath: p.join(folder, name),
                fileName: name,
              ),
          ],
        ),
    ];
  }

  @override
  Future<void> loadOlder({int count = 50}) async {}
  @override
  Future<void> sendTyping(bool active) async {}
  @override
  Future<void> sendMedia(
    List<UploadInput> inputs, {
    required Object revision,
    String text = '',
    int? replyToId,
  }) async {
    expect(text, isEmpty);
    expect(replyToId, isNull);
    if (targets == null) {
      relay.addAll(inputs);
      return;
    }
    final target = ref.read(darkChatProvider(destination));
    await target.dispatch(
      revision: revision,
      text: text,
      inputs: inputs,
      deliver: (body, files) async {
        expect(body, isEmpty);
        expect(files, hasLength(1));
        expect(await File(files.single.path).exists(), isTrue);
        targets!.add(destination);
        relay.addAll(files);
      },
    );
  }
}

Future<void> _open(
  WidgetTester t, {
  String folder = r'C:\QA',
  List<UploadInput>? relay,
  List<int>? targets,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  t.view.devicePixelRatio = 1;
  t.view.physicalSize =
      defaultTargetPlatform == TargetPlatform.windows
          ? const Size(900, 730)
          : const Size(320, 690);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        maxClientProvider.overrideWithValue(_Client()),
        chatsListProvider.overrideWith(_Chats.new),
        chatHistoryProvider.overrideWith(
          () => _History(folder, relay ?? [], targets),
        ),
        darkChatProvider.overrideWith(
          (_, id) => DarkChat(binding: () async => 'maxim_dm_v1_18_chat_$id'),
        ),
      ],
      child: const MaterialApp(home: ChatScreen(chatId: 42)),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _right(WidgetTester t, String label) async {
  final g = await t.startGesture(
    t.getCenter(find.text(label)),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await g.up();
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String label) async {
  await t.tap(find.text(label));
  if (label == 'Встречи') {
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
  } else {
    await t.pumpAndSettle();
  }
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  final desktop = TargetPlatformVariant.only(TargetPlatform.windows);

  testWidgets(
    'Long press offers a quote, multi-forward and share without destroying draft',
    (t) async {
      await _open(t);
      final field = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(TextField),
      );
      await t.enterText(field, 'мой черновик');
      await t.longPress(find.text('third.docx'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Поделиться'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(
        t.getCenter(find.text('Ответить')).dx,
        lessThan(t.getCenter(find.text('Переслать')).dx),
      );
      await _tap(t, 'Ответить');
      expect(find.text('third.docx'), findsNWidgets(2));
      expect(t.widget<TextField>(field).controller!.text, 'мой черновик');
      await t.tap(find.byTooltip('Отменить ответ'));
      await t.pumpAndSettle();
      await t.longPress(find.text('third.docx'));
      await t.pumpAndSettle();
      await t.tapAt(t.getCenter(find.text('first.txt')));
      await t.pumpAndSettle();
      expect(find.text('Ответить'), findsNothing);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      await _tap(t, 'Переслать');
      expect(
        t
            .widget<ForwardPickerScreen>(find.byType(ForwardPickerScreen))
            .messageIds,
        [50, 51],
      );
      await _tap(t, 'Встречи');
      expect(find.text('Переслать выбранные сообщения (2)?'), findsOneWidget);
      expect(find.textContaining('все вложения (3)'), findsOneWidget);
      await _tap(t, 'Отмена');
      await t.pageBack();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, 'мой черновик');
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets('Back cancels selection without opening the attachment', (
    t,
  ) async {
    await _open(t);
    await t.longPress(find.text('first.txt'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byTooltip('Поделиться'), findsNothing);
    expect(find.byType(ChatInput), findsOneWidget);
    expect(t.takeException(), isNull);
  }, variant: mobile);

  testWidgets(
    'Relay confirms destination before sending just original encrypted file',
    (t) async {
      final dir =
          (await t.runAsync(
            () => Directory.systemTemp.createTemp('maxim-file-relay-'),
          ))!;
      addTearDown(() => dir.delete(recursive: true));
      final file = File(p.join(dir.path, 'locked.darkm'));
      await t.runAsync(() => file.writeAsBytes([1, 3, ...List.filled(72, 45)]));
      final sent = <UploadInput>[];
      await _open(t, folder: dir.path, relay: sent);
      await t.longPress(find.text('Открыть .darkm'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Поделиться'), findsOneWidget);
      expect(find.text('Ответить'), findsNothing);
      await _tap(t, 'Переслать');
      await _tap(t, 'Встречи');
      expect(find.textContaining('исходный пароль'), findsOneWidget);
      expect(sent, isEmpty);
      await _tap(t, 'Отмена');
      expect(sent, isEmpty);
      await _tap(t, 'Встречи');
      await t.tap(find.text('Переслать'));
      await t.pump();
      for (var i = 0; i < 80 && sent.isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      await t.pumpAndSettle();
      expect(sent.single.path, file.path);
      expect(sent.single.fileName, 'locked.darkm');
      expect(sent.single.mimeType, 'application/octet-stream');
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets(
    'Right click on second file targets exact path and keeps encrypted actions separate',
    (t) async {
      final dir =
          (await t.runAsync(
            () => Directory.systemTemp.createTemp('maxim-desktop-'),
          ))!;
      addTearDown(() => dir.delete(recursive: true));
      final pdf = File(p.join(dir.path, 'second.pdf'));
      await t.runAsync(() => pdf.writeAsString('%PDF-dummy'));
      await _open(t, folder: dir.path);
      final calls = <MethodCall>[];
      const channel = MethodChannel('maxim/attachment_actions');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return true;
      });
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await _right(t, 'second.pdf');
      for (final name in [
        'Ответить',
        'Отправить в этот чат',
        'Переслать в другой чат',
        'Открыть файл',
        'Сохранить файл как',
        'Показать на компьютере',
        'Поделиться',
        'Закрепить',
        'Отметить непрочитанным',
        'Выбрать',
      ]) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      await _tap(t, 'Показать на компьютере');
      for (var i = 0; i < 50 && calls.isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump();
      }
      expect(calls.single.method, 'revealFile');
      expect(calls.single.arguments['path'], p.windows.normalize(pdf.path));
      await _right(t, 'second.pdf');
      await _tap(t, 'Выбрать');
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await t.tap(find.byTooltip('Отмена'));
      await t.pumpAndSettle();
      await _right(t, 'Открыть .darkm');
      expect(find.text('Сохранить файл как'), findsOneWidget);
      expect(find.text('Поделиться'), findsOneWidget);
      expect(find.text('Переслать в другой чат'), findsOneWidget);
      expect(find.text('Отправить в этот чат'), findsOneWidget);
      expect(find.text('Ответить'), findsNothing);
      expect(find.text('Закрепить'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: desktop,
  );

  testWidgets(
    'Ordinary video while Dark is enabled can be sent here or to another chat',
    (t) async {
      final dir =
          (await t.runAsync(
            () => Directory.systemTemp.createTemp('maxim-video-menu-'),
          ))!;
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Cache(dir);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        await dir.delete(recursive: true);
      });
      final video = File(p.join(dir.path, 'sample.mp4'));
      final payload = [
        0,
        0,
        0,
        24,
        ...'ftypisom'.codeUnits,
        ...List.filled(85, 19),
      ];
      await t.runAsync(() => video.writeAsBytes(payload));
      final sent = <UploadInput>[];
      final targets = <int>[];
      await _open(t, folder: dir.path, relay: sent, targets: targets);
      final scope = ProviderScope.containerOf(
        t.element(find.byType(ChatScreen)),
      );
      final dark = scope.read(darkChatProvider(42));
      await t.runAsync(
        () => dark.configure(dark.revision, 'local test phrase'),
      );
      await t.pumpAndSettle();
      expect(dark.unlocked, isTrue);
      final windows = defaultTargetPlatform == TargetPlatform.windows;
      Future<void> menu() async {
        final videoIcon = find.byIcon(Icons.play_circle_fill);
        if (windows) {
          final g = await t.startGesture(
            t.getCenter(videoIcon),
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await g.up();
        } else {
          await t.longPress(videoIcon);
        }
        await t.pumpAndSettle();
        expect(
          windows ? find.text('Поделиться') : find.byTooltip('Поделиться'),
          findsOneWidget,
        );
      }

      Future<void> confirm(int count) async {
        await t.tap(find.widgetWithText(FilledButton, 'Отправить'));
        for (var i = 0; i < 400; i++) {
          await t.pump(const Duration(milliseconds: 20));
          if (sent.length == count &&
              find.byType(LinearProgressIndicator).evaluate().isEmpty &&
              find.byType(ForwardPickerScreen).evaluate().isEmpty) {
            break;
          }
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(sent, hasLength(count));
        await t.pumpAndSettle();
      }

      final here = windows ? 'Отправить в этот чат' : 'В этот чат';
      await menu();
      await t.tap(find.text(here));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Шифрование включено'),
        ),
        findsOneWidget,
      );
      await _tap(t, 'Отмена');
      expect(sent, isEmpty);
      await menu();
      await t.tap(find.text(here));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await confirm(1);
      expect(targets, [42]);
      expect(sent.single.fileName, endsWith('.darkm'));
      await menu();
      await _tap(t, windows ? 'Переслать в другой чат' : 'Переслать');
      expect(find.text('Семья'), findsNothing);
      await _tap(t, 'Встречи');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Без шифрования'),
        ),
        findsOneWidget,
      );
      await confirm(2);
      expect(targets, [42, 22]);
      expect(sent.last.fileName, 'sample.mp4');
      expect(sent.last.type, MaxAttachType.video);
      expect(sent.last.durationMs, 2000);
      expect(await t.runAsync(video.readAsBytes), payload);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
