import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';

class _WebSocket extends Fake implements WebSocket {
  final inbound = StreamController<dynamic>();
  final written = <Uint8List>[];
  int closes = 0;
  @override
  Duration? pingInterval;
  @override
  int readyState = WebSocket.open;

  @override
  Stream<T> map<T>(T Function(dynamic) convert) => inbound.stream.map(convert);

  @override
  void add(dynamic data) => written.add(data as Uint8List);

  @override
  Future<void> close([int? code, String? reason]) async {
    closes++;
    readyState = WebSocket.closed;
    await inbound.close();
  }
}

class _Headers extends Fake implements HttpHeaders {
  final values = <String, Object>{};
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }
}

class _Upgrade extends Fake implements HttpClientRequest {
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async {
    throw const SocketException('Test stops before sending HTTP');
  }
}

class _HttpClient extends Fake implements HttpClient {
  final request = _Upgrade();
  Uri? target;
  bool aborted = false;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(method, 'GET');
    target = url;
    return request;
  }

  @override
  void close({bool force = false}) => aborted = force;
}

class _SecureSocket extends Fake implements SecureSocket {
  final sent = <Uint8List>[];
  int flushes = 0;
  int destroyed = 0;
  @override
  bool setOption(SocketOption option, bool enabled) => true;
  @override
  void add(List<int> data) => sent.add(Uint8List.fromList(data));
  @override
  Future<void> flush() async => flushes++;
  @override
  void destroy() => destroyed++;
}

void main() {
  test(
    'WEB uses the fixed secure upgrade without following redirects',
    () async {
      final client = _HttpClient();
      await HttpOverrides.runZoned(() async {
        await expectLater(
          MaxTransport.connect(web: true),
          throwsA(isA<SocketException>()),
        );
      }, createHttpClient: (_) => client);
      final uri = client.target!;
      expect(uri.scheme, 'https');
      expect(uri.host, 'api.oneme.ru');
      expect(uri.port, 443);
      expect(uri.path, '/websocket');
      expect(client.request.headers.values['origin'], 'https://web.max.ru');
      expect(client.request.followRedirects, isFalse);
      expect(client.aborted, isTrue);
    },
  );

  test('Binary WebSocket preserves byte boundaries and closes once', () async {
    final socket = _WebSocket();
    final transport = await MaxTransport.attachWebSocket(Future.value(socket));
    expect(socket.pingInterval, const Duration(seconds: 30));
    final input = transport.input.toList();
    final bytes = Uint8List.fromList([10, 0, 255, 2]);
    socket.inbound.add(bytes);
    socket.inbound.add(<int>[1, 2]);
    transport.add(bytes);
    await transport.flush();
    expect(socket.written.single, bytes);
    transport.destroy();
    transport.destroy();
    expect(await input, [
      bytes,
      [1, 2],
    ]);
    expect(socket.closes, 1);
    expect(socket.pingInterval, isNull);
    expect(() => transport.add(bytes), throwsA(isA<MaxNotConnected>()));
    await expectLater(transport.flush(), throwsA(isA<MaxNotConnected>()));
  });

  test(
    'Text, empty, oversized and invalid byte lists abort the stream',
    () async {
      for (final bad in <Object>[
        'text',
        Uint8List(0),
        Uint8List(4 * 1024 * 1024 + 11),
        <int>[256],
      ]) {
        final socket = _WebSocket();
        final transport = await MaxTransport.attachWebSocket(
          Future.value(socket),
        );
        final result = expectLater(
          transport.input.first,
          throwsA(isA<MaxError>()),
        );
        socket.inbound.add(bad);
        await result;
        expect(socket.closes, 1);
      }
    },
  );

  test('A late handshake closes instead of attaching to a new login', () async {
    final pending = Completer<WebSocket>();
    final socket = _WebSocket();
    await expectLater(
      MaxTransport.attachWebSocket(pending.future, timeout: Duration.zero),
      throwsA(isA<MaxTimeout>()),
    );
    final drained = socket.inbound.stream.drain<void>();
    pending.complete(socket);
    await drained;
    expect(socket.closes, 1);
    expect(socket.written, isEmpty);
  });

  test('Native TLS still forwards bytes and waits for flush', () async {
    final socket = _SecureSocket();
    final transport = MaxTransport.tls(socket);
    final data = Uint8List.fromList([10, 0, 1]);
    expect(transport.input, same(socket));
    transport.add(data);
    await transport.flush();
    expect(socket.sent.single, data);
    expect(socket.flushes, 1);
    transport.destroy();
    transport.destroy();
    expect(socket.destroyed, 1);
    expect(() => transport.add(data), throwsA(isA<MaxNotConnected>()));
  });
}
