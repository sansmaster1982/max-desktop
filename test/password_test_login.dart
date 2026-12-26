import 'dart:async';
import 'dart:typed_data';

import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';

/// Obtain the same opaque identity as a real login, entirely in memory.
/// Tests provide their own session, owner and password request callbacks.
Future<Object> passwordTestLogin(String platform) async {
  final client = _OfflineClient();
  try {
    await client.connect(deviceType: platform);
    await client.login('synthetic-local-login');
    return client.callSession!;
  } finally {
    await client.close();
  }
}

final class _OfflineClient extends MaxClient {
  _OfflineClient() : super(deviceIdLoader: () async => 'synthetic-device');

  @override
  Future<MaxTransport> openSocket() async => _LoginSocket();
}

final class _LoginSocket implements MaxTransport {
  final _input = StreamController<Uint8List>();

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final op = header.getUint16(4);
    final payload = switch (op) {
      MaxOp.init => const <String, Object?>{},
      MaxOp.login => const <String, Object?>{
        'profile': {
          'contact': {'id': 42},
        },
      },
      _ => throw StateError('Unexpected request on test transport: $op'),
    };
    _input.add(
      MaxCodec.frame(seq: header.getUint16(2), opcode: op, payload: payload)
        ..[1] = 1,
    );
  }

  @override
  Future<void> flush() async {}

  @override
  void destroy() => unawaited(_input.close());
}
