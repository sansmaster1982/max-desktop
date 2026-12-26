import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../core/constants.dart';
import '../../core/errors.dart';

const _deadline = Duration(seconds: 15);
const _maxWebMessage = 4 * 1024 * 1024 + 10;

/// One transport per authenticated connection. The protocol decoder may
/// receive several frames at once, or a frame split over several reads.
abstract interface class MaxTransport {
  factory MaxTransport.tls(SecureSocket socket) = _NativeTransport;

  static Future<MaxTransport> connect({required bool web}) async {
    if (!web) {
      return _limitHandshake(
        SecureSocket.connect(MaxProto.host, MaxProto.port, timeout: _deadline),
        MaxTransport.tls,
        (socket) => socket.destroy(),
        _deadline,
      );
    }

    final client = HttpClient()..connectionTimeout = _deadline;
    try {
      return await attachWebSocket(
        WebSocket.connect(
          // Dart 3.7 exposes an omitted WSS port as zero during the HTTPS upgrade.
          'wss://api.oneme.ru:443/websocket',
          headers: const {'Origin': 'https://web.max.ru'},
          compression: CompressionOptions.compressionOff,
          customClient: _UpgradeOnly(client),
        ),
      );
    } finally {
      // Successful upgrades detach their socket from the HTTP pool.
      // On timeout, abort unfinished HTTP requests as well.
      client.close(force: true);
    }
  }

  static Future<MaxTransport> attachWebSocket(
    Future<WebSocket> handshake, {
    Duration timeout = _deadline,
  }) => _limitHandshake(handshake, _WebTransport.new, _closeWeb, timeout);

  Stream<Uint8List> get input;
  void add(Uint8List data);
  Future<void> flush();
  void destroy();
}

// A Future timeout does not cancel the underlying TLS or HTTP upgrade.
Future<MaxTransport> _limitHandshake<T>(
  Future<T> handshake,
  MaxTransport Function(T) attach,
  void Function(T) discard,
  Duration timeout,
) {
  var expired = false;
  const failure = MaxTimeout('Истекло время подключения.');
  return handshake
      .then((socket) {
        try {
          if (expired) throw failure;
          return attach(socket);
        } catch (_) {
          discard(socket);
          rethrow;
        }
      })
      .timeout(
        timeout,
        onTimeout: () {
          expired = true;
          throw failure;
        },
      );
}

/// WebSocket.connect performs the RFC 6455 upgrade via HttpClient.openUrl.
/// Reject redirects before any GET is sent. Keep the platform TLS checks.
final class _UpgradeOnly implements HttpClient {
  _UpgradeOnly(this._client);
  final HttpClient _client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (method != 'GET' ||
        url.scheme != 'https' ||
        url.host != 'api.oneme.ru' ||
        url.port != 443 ||
        url.path != '/websocket' ||
        url.userInfo.isNotEmpty ||
        url.query.isNotEmpty ||
        url.fragment.isNotEmpty) {
      throw const MaxNotConnected('Недопустимый адрес сервера.');
    }
    final request = await _client.openUrl(method, url);
    request.followRedirects = false;
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Only a WebSocket upgrade is supported');
}

final class _NativeTransport implements MaxTransport {
  _NativeTransport(this._socket) {
    _socket.setOption(SocketOption.tcpNoDelay, true);
  }

  final SecureSocket _socket;
  bool _closed = false;

  @override
  Stream<Uint8List> get input => _socket;
  @override
  void add(Uint8List data) {
    if (_closed) throw const MaxNotConnected('closed');
    _socket.add(data);
  }

  @override
  Future<void> flush() async {
    if (_closed) throw const MaxNotConnected('closed');
    await _socket.flush();
  }

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }
}

void _closeWeb(WebSocket socket) {
  socket.pingInterval = null;
  socket.close(WebSocketStatus.goingAway).ignore();
}

final class _WebTransport implements MaxTransport {
  _WebTransport(this._socket) {
    _socket.pingInterval = const Duration(seconds: 30);
  }

  final WebSocket _socket;
  bool _closed = false;

  @override
  Stream<Uint8List> get input => _socket.map<Uint8List>((message) {
    if (message is! List<int> ||
        message.isEmpty ||
        message.length > _maxWebMessage ||
        message is! Uint8List && message.any((n) => n < 0 || n > 255)) {
      destroy();
      throw const MaxError('Неверное двоичное сообщение сервера.');
    }
    return message is Uint8List ? message : Uint8List.fromList(message);
  });

  @override
  void add(Uint8List data) {
    _checkOpen();
    if (data.isEmpty || data.length > _maxWebMessage) {
      throw const MaxError('Неверный размер кадра.');
    }
    _socket.add(data);
  }

  void _checkOpen() {
    if (_closed || _socket.readyState != WebSocket.open) {
      throw const MaxNotConnected('closed');
    }
  }

  // WebSocket.add queues one binary message. There is no IOSink.flush
  // here. Only a matching protocol response confirms the operation.
  @override
  Future<void> flush() async => _checkOpen();

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _closeWeb(_socket);
  }
}
