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
import 'package:maxim_messenger/data/max/models/forward_message.dart'
    show protectedForwardLabel;
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/chat_screen.dart';
import 'package:maxim_messenger/ui/screens/chat_search_screen.dart'
    show chatRowKey;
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

class _ForwardLog extends Fake implements MessagesRepository {
  final sent = <(int, int, int)>[];
  @override
  Future<void> forwardMessage({
    required int sourceChatId,
    required int messageId,
    required int targetChatId,
    required bool Function() current,
  }) async {
    expect(current(), isTrue);
    sent.add((sourceChatId, messageId, targetChatId));
  }
}

class _MixedLog extends _ForwardLog {
  final copies = <(int, String, List<String>)>[];

  @override
  Future<MaxMessage> sendText(
    int chatId,
    String text, {
    String? darkBinding,
    int? replyToId,
    String? replyToPreview,
  }) async {
    copies.add((chatId, text, const <String>[]));
    return _mixed.first.copyWith(id: 601);
  }

  @override
  Future<MaxMessage> sendMedia(
    int chatId,
    List<UploadInput> inputs, {
    String? darkBinding,
    String text = '',
    int? replyToId,
    void Function(int, double)? onProgress,
  }) async {
    copies.add((chatId, text, [for (final f in inputs) f.fileName!]));
    return _mixed.first.copyWith(id: 602);
  }
}

class _History extends ChatHistoryController {
  _History(this.folder, this.relay, this.targets, this.rows);
  final List<MaxMessage>? rows;
  final List<int>? targets;
  late int destination;
  final String folder;
  final List<UploadInput> relay;
  @override
  Future<List<MaxMessage>> build(int chatId) async {
    destination = chatId;
    if (rows != null) return rows!;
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
  List<MaxMessage>? rows,
  _ForwardLog? forward,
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
          () => _History(folder, relay ?? [], targets, rows),
        ),
        if (forward != null)
          messagesRepositoryProvider.overrideWith((_) async => forward),
        darkChatProvider.overrideWith(
          (_, id) => DarkChat(binding: () async => 'maxim_dm_v1_18_chat_$id'),
        ),
      ],
      child: const MaterialApp(home: ChatScreen(chatId: 42)),
    ),
  );
  await t.pumpAndSettle();
}

const _link = 'https://example.org/';
const _mixed = [
  MaxMessage(
    id: 95,
    chatId: 42,
    text: 'Начало',
    timeMs: 1000,
    direction: MessageDirection.incoming,
    status: MessageStatus.read,
  ),
  MaxMessage(
    id: 12,
    chatId: 42,
    text: 'Подпись',
    timeMs: 2000,
    direction: MessageDirection.outgoing,
    status: MessageStatus.delivered,
    attaches: [MaxAttach(type: MaxAttachType.file, fileName: 'demo.pdf')],
  ),
  MaxMessage(
    id: 56,
    chatId: 42,
    text: '',
    timeMs: 3000,
    direction: MessageDirection.incoming,
    attaches: [MaxAttach(type: MaxAttachType.file, fileName: 'paper.txt')],
  ),
  MaxMessage(
    id: 57,
    chatId: 42,
    text: _link,
    timeMs: 4000,
    direction: MessageDirection.outgoing,
  ),
];

Future<void> _toggle(WidgetTester t, String label) async {
  await t.tapAt(t.getCenter(find.text(label)));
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
    'Mixed desktop relay keeps locked text and original document together without revealing them',
    (t) async {
      final dir =
          (await t.runAsync(
            () => Directory.systemTemp.createTemp('maxim-locked-batch-'),
          ))!;
      addTearDown(() => dir.delete(recursive: true));
      final file = File(p.join(dir.path, 'locked.darkm'));
      await t.runAsync(() => file.writeAsBytes([1, 3, ...List.filled(72, 45)]));
      final packet = _mixed.first.copyWith(id: 42, text: 'AQE${'A' * 80}');
      final log = _MixedLog();
      await _open(
        t,
        forward: log,
        rows: [
          _mixed.first,
          packet,
          _mixed[2].copyWith(
            attaches: [
              MaxAttach(
                type: MaxAttachType.file,
                fileName: 'locked.darkm',
                localPath: file.path,
              ),
            ],
          ),
        ],
      );
      await _right(t, 'Открыть .darkm');
      await _tap(t, 'Выбрать');
      await t.tapAt(t.getCenter(find.byKey(chatRowKey(packet))));
      await t.pumpAndSettle();
      await _toggle(t, 'Начало');
      expect(find.text('Выбрано 3'), findsOneWidget);
      await _tap(t, 'Переслать');
      await _tap(t, 'Встречи');
      expect(find.textContaining('исходный пароль'), findsOneWidget);
      expect(log.sent, isEmpty);
      expect(log.copies, isEmpty);
      await t.tap(find.widgetWithText(FilledButton, 'Переслать'));
      for (var i = 0; i < 120 && log.copies.length < 2; i++) {
        await t.pump(const Duration(milliseconds: 25));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await t.pumpAndSettle();
      expect(log.sent, [(42, 95, 22)]);
      expect(log.copies, hasLength(2));
      expect(log.copies.first.$2, packet.text);
      expect(log.copies.last.$3, ['locked.darkm']);
      expect(log.copies.last.$1, 22);
      expect(find.byType(ForwardPickerScreen), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: desktop,
  );

  testWidgets(
    'Long press text, toggle rows and left circles, copy in chat order',
    (t) async {
      final copies = <String>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _open(t, rows: _mixed);
      await t.longPress(find.text(_link));
      await t.pumpAndSettle();
      expect(find.byTooltip('Копировать'), findsOneWidget);
      expect(find.byTooltip('Другие действия'), findsOneWidget);
      expect(find.byTooltip('Поделиться'), findsNothing);
      expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(3));
      expect(t.getCenter(find.byIcon(Icons.check_circle)).dx, lessThan(38));
      final paperCenter = t.getCenter(find.text('paper.txt'));
      await t.tapAt(Offset(17, paperCenter.dy));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      await _toggle(t, 'paper.txt');
      await _toggle(t, 'demo.pdf');
      await _toggle(t, 'Начало');
      expect(find.byIcon(Icons.check_circle), findsNWidgets(3));
      await _toggle(t, 'paper.txt');
      expect(find.byIcon(Icons.check_circle), findsNWidgets(4));
      expect(find.byTooltip('Поделиться'), findsNothing);
      await t.tap(find.byTooltip('Копировать'));
      await t.pumpAndSettle();
      expect(copies, ['Начало\nПодпись\n$_link']);
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets('A clipboard error leaves selected text available for retry', (
    t,
  ) async {
    final messenger = t.binding.defaultBinaryMessenger;
    var attempts = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (attempts++ == 0) throw PlatformException(code: 'clipboard-denied');
        expect(call.arguments['text'], 'Начало\n$_link');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _open(t, rows: _mixed);
    await t.longPress(find.text(_link));
    await t.pumpAndSettle();
    await _toggle(t, 'Начало');
    await t.tap(find.byTooltip('Копировать'));
    await t.pumpAndSettle();
    expect(find.text('Не удалось скопировать текст.'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    await t.tap(find.byTooltip('Копировать'));
    await t.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byIcon(Icons.check_circle), findsNothing);
    expect(t.takeException(), isNull);
  }, variant: mobile);

  testWidgets('Long pressing a photo also lets the user select text', (
    t,
  ) async {
    await _open(
      t,
      rows: [
        _mixed.first,
        _mixed[1].copyWith(
          attaches: const [
            MaxAttach(type: MaxAttachType.photo, fileName: 'demo.jpg'),
          ],
        ),
      ],
    );
    await t.longPress(find.byIcon(Icons.image_outlined));
    await t.pumpAndSettle();
    expect(find.byTooltip('Копировать'), findsOneWidget);
    await _toggle(t, 'Начало');
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    await _tap(t, 'Переслать');
    final picker = t.widget<ForwardPickerScreen>(
      find.byType(ForwardPickerScreen),
    );
    expect(picker.messageIds, [95, 12]);
    expect(picker.attachmentCount, 1);
    expect(t.takeException(), isNull);
  }, variant: mobile);

  testWidgets(
    'Mixed forwarding uses the original IDs and one explicit confirmation',
    (t) async {
      final log = _ForwardLog();
      await _open(t, rows: _mixed, forward: log);
      await t.longPress(find.text('demo.pdf'));
      await t.pumpAndSettle();
      await _toggle(t, _link);
      await _toggle(t, 'Начало');
      await _tap(t, 'Переслать');
      final picker = t.widget<ForwardPickerScreen>(
        find.byType(ForwardPickerScreen),
      );
      expect(picker.messageIds, [95, 12, 57]);
      expect(picker.attachmentCount, 1);
      await _tap(t, 'Встречи');
      expect(log.sent, isEmpty);
      expect(find.text('Переслать выбранные сообщения (3)?'), findsOneWidget);
      await _tap(t, 'Переслать');
      expect(log.sent, [(42, 95, 22), (42, 12, 22), (42, 57, 22)]);
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets(
    'Mixed selection includes protected originals but skips placeholders and pending rows',
    (t) async {
      final first = _mixed.first;
      final encrypted = first.copyWith(id: 3, text: 'AQE${'A' * 80}');
      final placeholder = first.copyWith(id: 4, text: protectedForwardLabel);
      await _open(
        t,
        rows: [
          first,
          first.copyWith(id: 2, text: 'Ждём', status: MessageStatus.pending),
          encrypted,
          placeholder,
          first.copyWith(
            id: 5,
            text: '',
            attaches: const [
              MaxAttach(type: MaxAttachType.file, fileName: 'test.darkm'),
            ],
          ),
        ],
      );
      await t.longPress(find.text('Начало'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
      await _toggle(t, 'Ждём');
      // A placeholder and a real locked message have the same visible label.
      await t.tapAt(t.getCenter(find.byKey(chatRowKey(placeholder))));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await t.tapAt(t.getCenter(find.byKey(chatRowKey(encrypted))));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(find.byTooltip('Копировать'), findsNothing);
      await _toggle(t, 'Открыть .darkm');
      expect(find.byIcon(Icons.check_circle), findsNWidgets(3));
      expect(find.byTooltip('Копировать'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await _toggle(t, 'Открыть .darkm');
      await t.tapAt(t.getCenter(find.byKey(chatRowKey(encrypted))));
      await t.pumpAndSettle();
      await _toggle(t, 'Начало');
      expect(find.byType(ChatInput), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: mobile,
  );

  testWidgets('Right-click text keeps file-only actions hidden', (t) async {
    await _open(t, rows: _mixed);
    await _right(t, 'Начало');
    expect(find.text('Копировать'), findsOneWidget);
    expect(find.text('Переслать'), findsOneWidget);
    expect(find.text('Отправить в этот чат'), findsNothing);
    expect(find.text('Поделиться'), findsNothing);
    await _tap(t, 'Выбрать');
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(t.takeException(), isNull);
  }, variant: desktop);

  testWidgets(
    'Windows with Dark enabled selects plain text, a document and a darkm together',
    (t) async {
      await _open(
        t,
        rows: [
          _mixed.first,
          _mixed[2],
          _mixed[2].copyWith(
            id: 85,
            timeMs: 4000,
            attaches: const [
              MaxAttach(type: MaxAttachType.file, fileName: 'locked.darkm'),
            ],
          ),
        ],
      );
      final scope = ProviderScope.containerOf(
        t.element(find.byType(ChatScreen)),
      );
      final dark = scope.read(darkChatProvider(42));
      await t.runAsync(
        () => dark.configure(dark.revision, 'local test phrase'),
      );
      await t.pumpAndSettle();
      expect(dark.unlocked, isTrue);
      await _right(t, 'paper.txt');
      await _tap(t, 'Выбрать');
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
      await t.tapAt(Offset(17, t.getCenter(find.text('Начало')).dy));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      await _toggle(t, 'Открыть .darkm');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Выбрано 3'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(3));
      expect(find.text('В этот чат'), findsOneWidget);
      expect(find.text('Переслать'), findsOneWidget);
      expect(find.byTooltip('Копировать'), findsNothing);
      await _toggle(t, 'paper.txt');
      expect(find.text('Выбрано 2'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
      await t.tap(find.byTooltip('Отмена'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(dark.unlocked, isTrue);
      expect(t.takeException(), isNull);
    },
    variant: desktop,
  );

  testWidgets(
    'Windows forwards selected rows back to this chat in history order',
    (t) async {
      final log = _ForwardLog();
      await _open(t, rows: _mixed, forward: log);
      await _right(t, 'demo.pdf');
      await _tap(t, 'Выбрать');
      await _toggle(t, 'Начало');
      expect(find.text('Выбрано 2'), findsOneWidget);
      await _tap(t, 'В этот чат');
      expect(find.byType(ForwardPickerScreen), findsNothing);
      expect(log.sent, isEmpty);
      final confirm = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Переслать'),
      );
      await t.tap(confirm);
      await t.pumpAndSettle();
      expect(log.sent, [(42, 95, 42), (42, 12, 42)]);
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: desktop,
  );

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
