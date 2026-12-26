import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A short-lived page for one WKWebView. Only static assets are served here.
/// Login state, call tickets, commands and the contact stay off the server.
final class IosCallPage {
  IosCallPage._(this._server, this.pageUrl);
  final HttpServer _server;
  final String pageUrl;
  static const _files = ['index.html', 'adapter.js', 'main.mjs', 'session.mjs'];
  static const _vendor = {
    'C5-Rnmn1.js':
        '45bc3ec27aa249a77bd4e1ea234c85674d5421819d4a80ddbbf48f09a08a3586',
    'BgEk880G.js':
        '46bcb172ea802aa9f47ef5632740ff898a301746147848572cd158a41f9ccdb8',
  };
  static Map<String, Uint8List>? _verified;

  static Future<Map<String, Uint8List>> _scripts() async {
    if (_verified != null) return _verified!;
    final client =
        HttpClient()
          ..autoUncompress = false
          ..connectionTimeout = const Duration(seconds: 10);
    try {
      final scripts = await Future.wait(
        _vendor.entries.map((item) async {
          final url = Uri.https(
            'web.max.ru',
            '/_app/immutable/chunks/${item.key}',
          );
          final request = await client.getUrl(url);
          request.followRedirects = false;
          request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          final response = await request.close();
          const max = 4 * 1024 * 1024;
          if (response.statusCode != 200 || response.contentLength > max) {
            throw const FormatException();
          }
          final bytes = BytesBuilder(copy: false);
          await for (final part in response) {
            if (bytes.length + part.length > max) throw const FormatException();
            bytes.add(part);
          }
          final data = bytes.takeBytes();
          if (sha256.convert(data).toString() != item.value) {
            throw const FormatException();
          }
          return MapEntry('vendor/${item.key}', data);
        }),
        eagerError: true,
      ).timeout(const Duration(seconds: 30));
      return _verified = Map.fromEntries(scripts);
    } finally {
      client.close(force: true);
    }
  }

  /// Windows passes the same verified bytes to WebView2 over a private pipe.
  /// Only the WKWebView path needs a loopback listener.
  static Future<Map<String, Uint8List>> loadAssets() async {
    final files = <String, Uint8List>{};
    for (final file in _files) {
      final bytes = await rootBundle.load('assets/calls_web/$file');
      files[file] = Uint8List.sublistView(bytes);
    }
    files.addAll(await _scripts());
    return files;
  }

  static Future<IosCallPage> open({
    required bool check,
    String? endpoint,
    bool video = false,
  }) async => _serve(await loadAssets(), check, endpoint, video);

  @visibleForTesting
  static Future<IosCallPage> testPage({
    required bool check,
    String? endpoint,
    bool video = false,
  }) => _serve({'index.html': Uint8List(0)}, check, endpoint, video);

  static Future<IosCallPage> _serve(
    Map<String, Uint8List> files,
    bool check,
    String? endpoint,
    bool video,
  ) async {
    String connect = check ? "'none'" : "'self' https: wss:";
    if (endpoint != null) {
      final uri = Uri.parse(endpoint);
      if (check ||
          uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          !RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(uri.host) ||
          uri.host.endsWith('.') ||
          uri.port < 1 ||
          uri.port > 65535 ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw const FormatException();
      }
      connect = uri.origin;
    }
    final random = Random.secure();
    final key =
        List.generate(
          24,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.idleTimeout = const Duration(seconds: 6);
    final authority = '127.0.0.1:${server.port}';
    final paths = {
      for (final entry in files.entries) '/$key/${entry.key}': entry.value,
    };
    server.listen((request) async {
      final response = request.response;
      try {
        final path = request.uri.toString();
        final data = paths[path];
        if (request.method != 'GET' ||
            request.headers.value('host') != authority ||
            request.connectionInfo?.remoteAddress.isLoopback != true ||
            data == null) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        final diagnostic = check || endpoint != null;
        final media = diagnostic ? '()' : '(self)';
        final camera = video ? media : '()';
        response.headers
          ..set(
            'Content-Type',
            path.endsWith('.html')
                ? 'text/html; charset=utf-8'
                : 'text/javascript; charset=utf-8',
          )
          ..set('Cache-Control', 'no-store')
          ..set('X-Content-Type-Options', 'nosniff')
          ..set('Referrer-Policy', 'no-referrer')
          ..set('Cross-Origin-Resource-Policy', 'same-origin')
          ..set(
            'Permissions-Policy',
            'camera=$camera, microphone=$media, geolocation=()',
          )
          ..set(
            'Content-Security-Policy',
            "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; "
                "media-src blob: 'self'; worker-src blob: 'self'; img-src 'self' data: blob:; "
                "connect-src $connect; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
          );
        response.add(data);
      } catch (_) {
        // The view may disappear during any asset request.
      } finally {
        try {
          await response.close();
        } catch (_) {}
      }
    }, onError: (Object _) {});
    return IosCallPage._(server, 'http://$authority/$key/index.html');
  }

  Future<void> close() async {
    await _server.close(force: true);
  }
}
