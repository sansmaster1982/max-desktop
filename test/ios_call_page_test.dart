import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/ios_call_page.dart';

void main() {
  final http = HttpClient()..findProxy = (_) => 'DIRECT';
  tearDownAll(() => http.close(force: true));
  Future<HttpClientResponse> get(
    String address, {
    String method = 'GET',
    String? host,
  }) async {
    final request = await http.openUrl(method, Uri.parse(address));
    if (host != null) request.headers.set('Host', host);
    final response = await request.close();
    await response.drain<void>();
    return response;
  }

  test(
    'loopback page uses a fresh URL and denies other paths, query, method and Host',
    () async {
      final page = await IosCallPage.testPage(check: true);
      final other = await IosCallPage.testPage(check: true);
      addTearDown(page.close);
      addTearDown(other.close);
      final url = page.pageUrl;
      expect(
        Uri.parse(url).path,
        matches(RegExp(r'^/[a-f0-9]{48}/index\.html$')),
      );
      expect(Uri.parse(url).path, isNot(Uri.parse(other.pageUrl).path));
      expect(Uri.parse(url).host, '127.0.0.1');
      final success = await get(url);
      expect(success.statusCode, 200);
      expect(success.headers.value('cache-control'), 'no-store');
      expect(
        success.headers.value('content-security-policy'),
        contains("connect-src 'none'"),
      );
      expect(
        success.headers.value('permissions-policy'),
        contains('camera=(), microphone=()'),
      );
      expect((await get('$url?x')).statusCode, 404);
      expect((await get(url, method: 'POST')).statusCode, 404);
      expect((await get(url, host: 'foo.invalid')).statusCode, 404);
      expect(
        (await get(url.replaceAll('index.html', 'unknown.js'))).statusCode,
        404,
      );
    },
  );
  test('access CSP restricts HTTPS origin, media and injection', () async {
    final page = await IosCallPage.testPage(
      check: false,
      endpoint: 'https://example.invalid:6504/api',
    );
    addTearDown(page.close);
    final info = (await get(page.pageUrl)).headers;
    expect(
      info.value('content-security-policy'),
      contains('connect-src https://example.invalid:6504;'),
    );
    expect(
      info.value('permissions-policy'),
      contains('camera=(), microphone=()'),
    );
    for (final bad in [
      'http://a.test',
      'https://login@a.test',
      'https://a.test#h',
      'https://a.test?a',
      'https://a.test;*',
    ]) {
      await expectLater(
        IosCallPage.testPage(check: false, endpoint: bad),
        throwsFormatException,
      );
    }
  });
  test('only video calls permit camera', () async {
    for (final video in [false, true]) {
      final page = await IosCallPage.testPage(check: false, video: video);
      addTearDown(page.close);
      final info = (await get(page.pageUrl)).headers;
      expect(
        info.value('permissions-policy'),
        contains(
          video
              ? 'camera=(self), microphone=(self)'
              : 'camera=(), microphone=(self)',
        ),
      );
    }
  });
}
