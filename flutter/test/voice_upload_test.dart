import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/data/repositories/upload_repository.dart';

const _audioId = 9007199254740993;

class _Transport implements MaxTransport {
  final frames = StreamController<Uint8List>();
  final ticket = <String, Object?>{
    'videoId': _audioId,
    'token': 'fixture',
    'url': 'https://upload.oneme.ru/audio',
  };
  final uploads = <Object?>[];
  @override
  Stream<Uint8List> get input => frames.stream;
  @override
  void add(Uint8List data) {
    final header = ByteData.sublistView(data);
    final op = header.getUint16(4);
    var response = <String, Object?>{};
    if (op == MaxOp.login) {
      response = {
        'profile': {
          'contact': {'id': 7},
        },
      };
    } else if (op == MaxOp.videoUpload) {
      uploads.add(MaxCodec.tryUnpack(data.sublist(10)));
      response = {
        'info': [ticket],
      };
    }
    frames.add(
      MaxCodec.frame(seq: header.getUint16(2), opcode: op, payload: response)
        ..[1] = 1,
    );
  }

  void notify(Map<String, Object?> fields) => frames.add(
    MaxCodec.frame(seq: 781, opcode: MaxOp.notifAttach, payload: fields),
  );
  @override
  Future<void> flush() async {}
  @override
  void destroy() {
    unawaited(frames.close());
  }
}

class _Client extends MaxClient {
  final transport = _Transport();
  @override
  Future<MaxTransport> openSocket() async => transport;
}

class _Db extends Fake implements AppDatabase {
  int writes = 0;
  @override
  Future<void> updateAttach(
    int rowId, {
    MaxAttachStatus? status,
    String? token,
    int? fileId,
    String? downloadUrl,
    String? localPath,
    double? progress,
  }) async {
    if (status != MaxAttachStatus.uploaded) return;
    expect(rowId, 17);
    expect(token, 'fixture');
    expect(fileId, _audioId);
    writes++;
  }
}

void main() {
  late _Client client;
  late _Transport socket;
  late File source;
  late _Db db;
  late RecordedVoiceInput clip;
  late UploadRepository repo;
  late Future<http.Response> Function(http.Request) handler;
  const data = [0xff, 0xf1, 0x50, 0x40, 0, 0, 4, 5];
  setUp(() async {
    client = _Client();
    await client.connect(deviceType: 'WEB');
    await client.login('fixture');
    socket = client.transport;
    source = File(
      '${(await Directory.systemTemp.createTemp('maxim-audio-')).path}/voice.aac',
    );
    await source.writeAsBytes(data);
    clip = RecordedVoiceInput(path: source.path, durationMs: 8000);
    db = _Db();
    repo = UploadRepository(
      client: client,
      db: db,
      audioReadyTimeout: const Duration(milliseconds: 200),
      httpClient: MockClient((req) => handler(req)),
    );
  });
  tearDown(() async {
    repo.close();
    await client.close();
    await source.parent.delete(recursive: true);
  });
  test('8 s voice, numeric request, early push and empty 200', () async {
    handler = (req) async {
      expect(req.method, 'POST');
      expect(req.headers['content-type'], 'audio/aac');
      expect(req.headers['content-range'], 'bytes 0-7/8');
      expect(
        req.headers['content-disposition'],
        'attachment; filename=voice.aac',
      );
      expect(req.bodyBytes, data);
      expect(req.followRedirects, isFalse);
      expect(req.headers.containsKey('Authorization'), isFalse);
      socket.notify({'audioId': _audioId});
      await Future<void>.delayed(Duration.zero);
      return http.Response('', 200);
    };
    final result = await repo.upload(clip, 17);
    expect(socket.uploads, [
      {'count': 1, 'type': 2, 'uploaderType': 0},
    ]);
    expect(db.writes, 1);
    expect(result.toServerPayload(), {
      '_type': 'AUDIO',
      'token': 'fixture',
      'duration': 8000,
      'audioId': _audioId,
    });
  });
  test('delayed ready notification and full range 201', () async {
    socket.ticket['videoId'] = '$_audioId';
    handler = (req) async {
      Timer(
        const Duration(milliseconds: 10),
        () => socket.notify({'audioId': '$_audioId'}),
      );
      return http.Response('', 201, headers: {'range': 'bytes 0-7/8'});
    };
    await repo.upload(clip, 17);
    expect(db.writes, 1);
  });
  test('a decimal audioId ticket must match the audio confirmation', () async {
    socket.ticket.remove('videoId');
    socket.ticket['audioId'] = '$_audioId';
    handler = (req) async {
      socket.notify({'audioId': _audioId});
      return http.Response('', 200);
    };
    final voice = await repo.upload(clip, 17);
    expect(voice.fileId, _audioId);
    expect(db.writes, 1);
  });
  test('invalid voice ticket IDs never receive an upload', () async {
    handler = (_) async => fail('unexpected upload');
    for (final invalid in ['0x01', '10.1', '0', '2e4', '9223372036854775808']) {
      socket.ticket['videoId'] = invalid;
      await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    }
    expect(db.writes, 0);
  });
  test('another audio, video or file id does not confirm the upload', () async {
    handler = (_) async {
      socket.notify({'videoId': _audioId, 'fileId': _audioId, 'audioId': 8});
      return http.Response('{"token":"fake"}', 200);
    };
    await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    expect(db.writes, 0);
  });
  test('op 136 confirms only an exact decimal ID in the audio field', () async {
    handler = (_) async {
      socket.notify({
        'audioId': '0x${_audioId.toRadixString(16)}',
        'error': 'no',
      });
      socket.notify({'audioId': ' $_audioId', 'error': 'no'});
      socket.notify({
        'fileId': '$_audioId',
        'videoId': '$_audioId',
        'error': 'no',
      });
      socket.notify({'audioId': '$_audioId'});
      return http.Response('', 200);
    };
    expect((await repo.upload(clip, 17)).fileId, _audioId);
    expect(db.writes, 1);
  });
  test('failed processing beats successful POST and later success', () async {
    handler = (_) async {
      socket.notify({'audioId': _audioId, 'error': 'no'});
      socket.notify({'audioId': _audioId});
      return http.Response('', 200);
    };
    await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    expect(db.writes, 0);
  });
  test('missing ticket or untrusted host never receives voice bytes', () async {
    handler = (_) async => fail('unexpected upload');
    socket.ticket['url'] = 'https://max.ru.invalid/voice';
    await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    socket.ticket['url'] = 'https://upload.oneme.ru/voice';
    socket.ticket.remove('token');
    await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    expect(db.writes, 0);
  });
  test(
    'partial, rejected, redirect and HTTP errors never mark success',
    () async {
      for (final response in [
        http.Response('', 201),
        http.Response('', 201, headers: {'x-last-known-byte': '4'}),
        http.Response('', 200, headers: {'range': '0-3'}),
        http.Response('{"error_code":1}', 200),
        http.Response('', 307),
        http.Response('', 403),
        http.Response('', 503),
      ]) {
        handler = (_) async {
          socket.notify({'audioId': _audioId});
          return response;
        };
        await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
      }
      expect(db.writes, 0);
    },
  );
  test('session closed during POST invalidates an early push', () async {
    handler = (_) async {
      socket.notify({'audioId': _audioId});
      await client.close();
      return http.Response('', 200);
    };
    await expectLater(repo.upload(clip, 17), throwsA(isA<UploadError>()));
    expect(db.writes, 0);
  });
}
