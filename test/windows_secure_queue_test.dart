import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/local/windows_secure_queue.dart';

// Like the Windows implementation, each writer loads an entire snapshot,
// yields to the event loop, then replaces the map instead of updating one key.
class _SnapshotStorage extends FlutterSecureStoragePlatform {
  Map<String, String> data = {};
  final calls = <String>[];
  final seenOptions = <Map<String, String>>[];
  int active = 0;
  bool overlap = false;
  Completer<void>? hold;
  final failure = StateError('test storage unavailable');

  Future<T> _access<T>(
    String action,
    Map<String, String> options,
    T Function(Map<String, String>) finish,
  ) async {
    calls.add(action);
    seenOptions.add(options);
    active++;
    overlap |= active > 1;
    try {
      final snapshot = Map.of(data);
      await hold?.future;
      if (action == 'write:fail') throw failure;
      return finish(snapshot);
    } finally {
      active--;
    }
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _access('write:$key', options, (snapshot) {
    data = snapshot..[key] = value;
  });

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) {
    if (key == 'throw') throw failure;
    return _access('read:$key', options, (snapshot) => snapshot[key]);
  }

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) => _access('has:$key', options, (snapshot) => snapshot.containsKey(key));

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => _access('delete:$key', options, (snapshot) {
    data = snapshot..remove(key);
  });

  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) =>
      _access('readAll', options, (snapshot) => snapshot);

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _access('deleteAll', options, (_) {
        data = {};
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SnapshotStorage fake;

  setUp(() {
    final original = FlutterSecureStoragePlatform.instance;
    addTearDown(() => FlutterSecureStoragePlatform.instance = original);
    fake = _SnapshotStorage();
    FlutterSecureStoragePlatform.instance = fake;
    installWindowsSecureQueue();
  });

  test(
    'independent storage clients cannot lose a chat save to a settings write',
    () async {
      const binding = 'maxim_dm_v1_7_peer_51';
      final chat = SecureStorage();
      final preferences = FlutterSecureStorage();
      final account = SecureStorage();
      final hold = fake.hold = Completer<void>();
      final saves = Future.wait([
        chat.writeDarkPassword(binding, 'fixture'),
        preferences.write(key: 'theme', value: 'dark'),
        account.writeMyUserId(7),
      ]);
      final readBack = SecureStorage().readDarkPassword(binding);
      await Future<void>.delayed(Duration.zero);
      expect(fake.calls, ['write:maxim_dm_password_$binding']);
      hold.complete();
      await saves;
      expect(await readBack, 'fixture');
      expect(await preferences.read(key: 'theme'), 'dark');
      expect(await account.readMyUserId(), 7);
      expect(fake.overlap, isFalse);
    },
  );

  test(
    'reads, migrations, writes and deletes stay ordered with their options',
    () async {
      final queued = FlutterSecureStoragePlatform.instance;
      installWindowsSecureQueue();
      expect(FlutterSecureStoragePlatform.instance, same(queued));
      const options = {'useBackwardCompatibility': 'false'};
      final first = queued.write(key: 'a', value: '1', options: options);
      final has = queued.containsKey(key: 'a', options: options);
      final all = queued.readAll(options: options);
      final remove = queued.delete(key: 'a', options: options);
      final absent = queued.read(key: 'a', options: options);
      final second = queued.write(key: 'b', value: '2', options: options);
      final clear = queued.deleteAll(options: options);
      await Future.wait([first, remove, second, clear]);
      expect(await has, isTrue);
      expect(await all, {'a': '1'});
      expect(await absent, isNull);
      expect(fake.data, isEmpty);
      expect(fake.calls, [
        'write:a',
        'has:a',
        'readAll',
        'delete:a',
        'read:a',
        'write:b',
        'deleteAll',
      ]);
      expect(fake.seenOptions, everyElement(equals(options)));
      expect(fake.overlap, isFalse);
    },
  );

  test(
    'errors reach the original callers without blocking later saves',
    () async {
      const storage = FlutterSecureStorage();
      final failure = throwsA(same(fake.failure));
      final asyncFailure = expectLater(
        storage.write(key: 'fail', value: 'v'),
        failure,
      );
      final syncFailure = expectLater(storage.read(key: 'throw'), failure);
      final save = storage.write(key: 'good', value: 'ok');
      await Future.wait([asyncFailure, syncFailure, save]);
      expect(await storage.read(key: 'good'), 'ok');
      expect(fake.overlap, isFalse);
    },
  );
}
