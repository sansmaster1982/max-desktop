import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/repositories/retry_file.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late File source;
  const bytes = [1, 2, 3, 4];
  final digest = sha256.convert(bytes).toString();

  setUp(() async {
    root = await Directory.systemTemp.createTemp('retry-file-test-');
    source = await File(p.join(root.path, 'sample.png')).writeAsBytes(bytes);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<void> refuse(String path, int size, String hash) async {
    var submitted = false;
    await expectLater(
      withVerifiedRetryFile<void>(path, size, hash, (_) async {
        submitted = true;
      }),
      throwsA(isA<RetryFileMissing>()),
    );
    expect(submitted, isFalse);
  }

  test('multi-chunk digest and copy preserve every byte', () async {
    final data = Uint8List(256 * 1024 + 37);
    for (var i = 0; i < data.length; i++) {
      data[i] = i % 251;
    }
    await source.writeAsBytes(data);
    final hash = await retryFileDigest(source.path, data.length);
    expect(hash, sha256.convert(data).toString());
    final copy = await withVerifiedRetryFile(source.path, data.length, hash!, (
      file,
    ) async {
      expect(file.path, isNot(source.path));
      expect(await file.readAsBytes(), data);
      return file;
    });
    expect(await copy.exists(), isFalse);
    expect(await copy.parent.exists(), isFalse);
    expect(await source.readAsBytes(), data);
  });

  test('missing, empty, invalid size and directory never upload', () async {
    for (final size in [null, -1, 0, 3, 5]) {
      expect(await retryFileDigest(source.path, size), isNull);
      if (size != null) await refuse(source.path, size, digest);
    }
    expect(await retryFileDigest(root.path, bytes.length), isNull);
    await refuse(root.path, bytes.length, digest);
    await source.writeAsBytes([]);
    expect(await retryFileDigest(source.path, 0), isNull);
    await refuse(source.path, 0, sha256.convert([]).toString());
    await source.delete();
    expect(await retryFileDigest(source.path, bytes.length), isNull);
    await refuse(source.path, bytes.length, digest);
  });

  test(
    'no digest or replacement of the same length cannot authorize retry',
    () async {
      await refuse(source.path, bytes.length, '');
      await refuse(source.path, bytes.length, 'bad');
      final modified = await source.lastModified();
      await source.writeAsBytes(bytes.reversed.toList());
      await source.setLastModified(modified);
      await refuse(source.path, bytes.length, digest);
      expect(await source.readAsBytes(), bytes.reversed.toList());
    },
  );

  test(
    'replacing the original after verification cannot affect the copy',
    () async {
      final result = await withVerifiedRetryFile(
        source.path,
        bytes.length,
        digest,
        (copy) async {
          await source.writeAsBytes([5, 6, 7, 8]);
          return copy.readAsBytes();
        },
      );
      expect(result, bytes);
      expect(await source.readAsBytes(), [5, 6, 7, 8]);
    },
  );

  test('a source changed during staging never reaches the uploader', () async {
    var checks = 0;
    await IOOverrides.runZoned(
      () => refuse(source.path, bytes.length, digest),
      fseGetType: (path, follow) async {
        if (!follow && p.equals(path, source.path) && ++checks == 2) {
          // Change the original after the last read but before the post-check.
          // The copy on its own would still match the digest.
          await source.writeAsBytes([9]);
        }
        return FileSystemEntity.typeSync(path, followLinks: follow);
      },
    );
    expect(await source.readAsBytes(), [9]);
  });

  test(
    'cache error and uploader error are distinct, copy always cleaned',
    () async {
      final cacheFailure = IOOverrides.runZoned(
        () => withVerifiedRetryFile<void>(
          source.path,
          bytes.length,
          digest,
          (_) async => fail('no upload when staging fails'),
        ),
        getSystemTempDirectory: () => Directory(source.path),
      );
      await expectLater(cacheFailure, throwsA(isA<RetryFileCacheError>()));

      final error = FileSystemException('from uploader');
      late File staged;
      await expectLater(
        withVerifiedRetryFile<void>(source.path, bytes.length, digest, (
          file,
        ) async {
          staged = file;
          throw error;
        }),
        throwsA(same(error)),
      );
      expect(await staged.parent.exists(), isFalse);
      expect(await source.readAsBytes(), bytes);
    },
  );

  for (final directory in [false, true]) {
    final kind = directory ? 'parent directory' : 'file';
    test('matching bytes behind a symlinked $kind are rejected', () async {
      final target = directory ? root.path : source.path;
      if (Platform.isWindows) {
        // Creating symlinks requires a privilege that CI may not have.
        await IOOverrides.runZoned(
          () => refuse(source.path, bytes.length, digest),
          fseGetType:
              (path, follow) async =>
                  !follow && p.equals(path, target)
                      ? FileSystemEntityType.link
                      : FileSystemEntity.typeSync(path, followLinks: follow),
        );
      } else {
        final link = await Link(p.join(root.path, 'link')).create(target);
        final path = directory ? p.join(link.path, 'sample.png') : link.path;
        expect(await retryFileDigest(path, bytes.length), isNull);
        await refuse(path, bytes.length, digest);
      }
      expect(await source.readAsBytes(), bytes);
    });
  }
}
