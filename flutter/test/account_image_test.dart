import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maxim_messenger/ui/widgets/account_image.dart';

void main() {
  const source = 'https://img.oneme.ru/photo?sig=private&fn=sqr_320';
  final key = accountImageKey(1, source)!;
  final metadata = AccountImageFiles.source(source);
  final safeFailure = throwsA(
    isA<HttpException>().having(
      (e) => e.toString(),
      'diagnostics',
      isNot(contains('private')),
    ),
  );

  test(
    'rejects invalid sources before reading cache or sending a GET',
    () async {
      final files = AccountImageFiles(
        client: MockClient((_) async => fail('unexpected network request')),
      );
      for (final bad in [
        'http://img.oneme.ru/p?sig=private',
        'https://img.oneme.ru.invalid/p',
        'https://user@max.ru/p',
        'https://max.ru:80/p',
        'file:///tmp/p',
        '//max.ru/p',
        '',
      ]) {
        expect(accountImageKey(1, bad), isNull);
        await expectLater(
          files.get(key, headers: AccountImageFiles.source(bad)),
          safeFailure,
        );
      }
      await expectLater(files.get(source), safeFailure);
    },
  );

  test(
    'signed GET keeps account isolation, content and cache validation',
    () async {
      expect(key, isNot(contains('private')));
      expect(key, isNot(accountImageKey(2, source)));
      expect(key, isNot(accountImageKey(1, '$source&v=2')));
      final files = AccountImageFiles(
        client: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.toString(), source);
          expect(request.followRedirects, isFalse);
          if (request.headers.isEmpty) {
            return http.Response.bytes([1, 2], 200, headers: {'etag': '"tag"'});
          }
          expect(request.headers, {'if-none-match': '"tag"'});
          return http.Response('', 304);
        }),
      );
      final image = await files.get(key, headers: metadata);
      expect(await image.content.expand((chunk) => chunk).toList(), [1, 2]);
      expect(image.eTag, '"tag"');
      final checked = await files.get(
        key,
        headers: {
          ...metadata,
          'if-none-match': image.eTag!,
          'cookie': 'private',
        },
      );
      expect(checked.statusCode, 304);
    },
  );

  test('never follows redirects or discloses either signed URL', () async {
    for (final status in [301, 302, 303, 307, 308]) {
      for (final location in [
        'http://img.oneme.ru/p?sig=private',
        'https://outside.invalid/p?sig=private',
        '/p?sig=private',
      ]) {
        var requests = 0;
        final files = AccountImageFiles(
          client: MockClient((request) async {
            requests++;
            expect(request.followRedirects, isFalse);
            return http.Response('', status, headers: {'location': location});
          }),
        );
        await expectLater(files.get(key, headers: metadata), safeFailure);
        expect(requests, 1);
      }
    }
  });

  test('redacts transport errors before and during download', () async {
    final error = http.ClientException('failed', Uri.parse(source));
    final failed = AccountImageFiles(
      client: MockClient((_) async => throw error),
    );
    await expectLater(failed.get(key, headers: metadata), safeFailure);
    final interrupted = AccountImageFiles(
      client: MockClient.streaming((_, __) async {
        return http.StreamedResponse(Stream.error(error), 200);
      }),
    );
    final image = await interrupted.get(key, headers: metadata);
    await expectLater(image.content.drain<void>(), safeFailure);
  });
}
