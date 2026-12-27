import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/state/dark_chat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sourcePassword = 'first test passphrase';
  const targetPassword = 'second test passphrase';
  const name = 'Документ.bin';
  final content = Uint8List.fromList([0, 1, 42, 255, 99]);
  late DarkChat source;
  late DarkChat target;
  late Object revision;
  late File original;
  late Directory cache;
  late bool revokeAtWrite;
  late List<UploadInput> delivered;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    cache = await Directory.systemTemp.createTemp('maxim-relay-test-');
    addTearDown(() => cache.delete(recursive: true));
    delivered = [];
    revokeAtWrite = false;
    source = DarkChat(
      binding: () async => 'maxim_dm_v1_42_peer_77',
      cache: () async => cache,
    );
    target = DarkChat(
      binding: () async => 'maxim_dm_v1_42_peer_88',
      cache: () async {
        // Revoke access after the input was read, before delivery.
        if (revokeAtWrite) source.lock();
        return cache;
      },
    );
    addTearDown(source.dispose);
    addTearDown(target.dispose);
    await Future.wait([source.ready, target.ready]);
    await source.configure(source.revision, sourcePassword);
    await target.configure(target.revision, targetPassword);
    revision = source.revision;
    original = File.fromUri(cache.uri.resolve('original.darkm'));
    await original.writeAsBytes(
      await DarkMessage.encryptDocument(name, content, sourcePassword),
    );
  });

  Future<void> forward() => target.dispatch(
    revision: target.revision,
    text: '',
    inputs: [UploadInput.fromPath(original.path)],
    relaySource: (chat: source, revision: revision),
    deliver: (body, files) async {
      expect(body, isEmpty);
      delivered.addAll(files);
    },
  );

  test(
    'recipient opens a relayed document with its own chat password',
    () async {
      final before = await original.readAsBytes();
      await forward();
      final file = delivered.single;
      expect(file.type, MaxAttachType.file);
      expect(file.fileName, endsWith('.darkm'));
      expect(file.path, isNot(original.path));
      expect(await original.readAsBytes(), before);
      expect(await File(file.path).readAsBytes(), isNot(equals(before)));
      expect(
        await cache.list().map((f) => f.path).toList(),
        unorderedEquals([original.path, file.path]),
      );
      final received = await target.openFile(file.path, target.revision);
      expect(received.name, name);
      expect(received.data, content);
    },
  );

  test('reopening the source does not restore a revoked selection', () async {
    source.lock();
    await source.configure(source.revision, sourcePassword);
    expect(source.unlocked, isTrue);
    expect(source.current(revision), isFalse);
    await expectLater(forward(), throwsA(isA<DarkChatError>()));
    expect(delivered, isEmpty);
  });

  test('locking the source during preparation stops the write', () async {
    revokeAtWrite = true;
    await expectLater(forward(), throwsA(isA<DarkChatError>()));
    expect(source.current(revision), isFalse);
    expect(delivered, isEmpty);
  });
}
