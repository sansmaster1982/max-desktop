import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/core/errors.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';
import 'package:maxim_messenger/data/repositories/upload_repository.dart';

const _id = 9007199254740993;

// 2x2 RGB, red/green/blue/white pixels. Includes valid IDAT and CRCs.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM'
  '/////w8AH+4F+7C4l8kAAAAASUVORK5CYII=',
);

Matcher _failsWith(UploadIssue issue, {int? status}) => throwsA(
  isA<UploadError>()
      .having(classifyUploadError, 'issue', issue)
      .having((e) => e.httpStatus, 'HTTP status', status)
      .having((e) => e.toString(), 'diagnostic', isNot(contains('private'))),
);

class _Client extends MaxClient implements MaxTransport {
  final frames = StreamController<Uint8List>();
  final ticket = <String, Object?>{
    'fileId': _id,
    'url': 'https://upload.oneme.ru/doc',
  };
  final uploads = <(int, Object?)>[];
  @override
  Future<MaxTransport> openSocket() async => this;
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
    } else if (op == MaxOp.photoUpload) {
      uploads.add((op, MaxCodec.tryUnpack(data.sublist(10))));
      response = {'url': ticket['url']};
    } else if (op == MaxOp.fileUpload || op == MaxOp.videoUpload) {
      uploads.add((op, MaxCodec.tryUnpack(data.sublist(10))));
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
    MaxCodec.frame(seq: 242, opcode: MaxOp.notifAttach, payload: fields),
  );
  @override
  Future<void> flush() async {}
  @override
  void destroy() => unawaited(frames.close());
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
    if (token == 'photo-fixture') {
      expect(fileId, isNull);
    } else {
      expect(fileId, _id);
    }
    expect(progress, 1);
    writes++;
  }
}

void main() {
  late _Client client;
  late _Db db;
  late File source;
  late UploadRepository repo;
  late Future<http.Response> Function(http.Request) handler;
  const data = [1, 2, 0, 3, 0xff];
  setUp(() async {
    client = _Client();
    await client.connect(deviceType: 'WEB');
    await client.login('fixture');
    source = File(
      '${(await Directory.systemTemp.createTemp('maxim-file-')).path}/план 1.pdf',
    );
    await source.writeAsBytes(data);
    db = _Db();
    repo = UploadRepository(
      client: client,
      db: db,
      attachmentReadyTimeout: const Duration(milliseconds: 200),
      httpClient: MockClient((req) => handler(req)),
    );
  });
  tearDown(() async {
    repo.close();
    await client.close();
    await source.parent.delete(recursive: true);
  });
  test(
    'photo via gallery uses multipart, same image as document uses FILE',
    () async {
      const name = 'каникулы.PNG';
      final image = File('${source.parent.path}/$name');
      await image.writeAsBytes(_png);
      final imageInput = UploadInput.fromPath(image.path);
      expect(imageInput.mimeType, 'image/png');
      handler = (req) async {
        expect(
          req.headers['content-type'],
          startsWith('multipart/form-data; boundary='),
        );
        expect(req.followRedirects, isFalse);
        expect(req.headers.containsKey('content-range'), isFalse);
        final form = String.fromCharCodes(req.bodyBytes);
        expect(form, contains('name="file"; filename="image.png"'));
        expect(form, contains(String.fromCharCodes(_png)));
        return http.Response(
          '{"photos":{"42":{"token":"photo-fixture"}}}',
          200,
        );
      };
      final photo = await repo.upload(imageInput, 17);
      expect(client.uploads.single.$1, 80);
      expect(client.uploads.single.$2, {'count': 1, 'profile': false});
      expect(photo.toServerPayload(), {
        '_type': 'PHOTO',
        'photoToken': 'photo-fixture',
      });
      handler = (req) async {
        expect(req.headers['content-type'], 'image/png');
        expect(req.headers['content-range'], 'bytes 0-76/77');
        expect(
          req.headers['content-disposition'],
          'attachment; filename=${Uri.encodeComponent(name)}',
        );
        expect(req.bodyBytes, _png);
        client.notify({'fileId': _id});
        return http.Response('', 200);
      };
      final document = await repo.upload(
        UploadInput(
          path: image.path,
          type: MaxAttachType.file,
          fileName: name,
          mimeType: imageInput.mimeType,
        ),
        17,
      );
      expect(client.uploads.last.$1, 87);
      expect(document.toServerPayload(), {'_type': 'FILE', 'fileId': _id});
      expect(db.writes, 2);
    },
  );
  test('only network and timeout exceptions are transient', () {
    for (final (error, issue) in <(Object, UploadIssue)>[
      (const MaxNotConnected('private'), UploadIssue.connection),
      (const SocketException('private'), UploadIssue.connection),
      (http.ClientException('private'), UploadIssue.connection),
      (TimeoutException('private'), UploadIssue.timeout),
      (const MaxTimeout('private'), UploadIssue.timeout),
      (const MaxRejected('private', 3), UploadIssue.rejected),
      (const FileSystemException('private'), UploadIssue.missing),
      (const UploadError('legacy'), UploadIssue.unknown),
      (StateError('private'), UploadIssue.unknown),
    ]) {
      expect(classifyUploadError(error), issue);
    }
    expect(UploadIssue.values.where((issue) => issue.transient), [
      UploadIssue.connection,
      UploadIssue.timeout,
    ]);
  });
  test('PNG preserves HTTP status, never echoes refusal body or URL', () async {
    final image = File('${source.parent.path}/q10.png');
    await image.writeAsBytes(_png);
    client.ticket['url'] = 'https://upload.oneme.ru/doc?auth=private';
    for (final input in [
      UploadInput.fromPath(image.path),
      UploadInput(
        path: image.path,
        type: MaxAttachType.file,
        fileName: 'q10.png',
        mimeType: 'image/png',
      ),
    ]) {
      for (final code in [307, 403, 415, 503]) {
        handler = (req) async {
          if (input.type == MaxAttachType.file) {
            expect(req.bodyBytes, _png);
            expect(req.headers['content-type'], 'image/png');
            client.notify({'fileId': _id});
          }
          return http.Response('private', code);
        };
        await expectLater(
          repo.upload(input, 17),
          _failsWith(UploadIssue.http, status: code),
        );
      }
      handler = (req) async => http.Response('{"error_code":"private"}', 200);
      await expectLater(
        repo.upload(input, 17),
        _failsWith(UploadIssue.rejected),
      );
    }
    expect(db.writes, 0);
  });
  test('HTTP refusal wins even if the session closes during POST', () async {
    handler = (req) async {
      await client.close();
      return http.Response('private', 413);
    };
    await expectLater(
      repo.upload(UploadInput.fromPath(source.path), 17),
      _failsWith(UploadIssue.http, status: 413),
    );
    expect(db.writes, 0);
  });
  test('transport exception and timeout do not mark files uploaded', () async {
    final input = UploadInput.fromPath(source.path);
    handler = (req) async => throw http.ClientException('private', req.url);
    await expectLater(
      repo.upload(input, 17),
      _failsWith(UploadIssue.connection),
    );
    handler = (req) async => throw TimeoutException('private');
    await expectLater(repo.upload(input, 17), _failsWith(UploadIssue.timeout));
    expect(db.writes, 0);
  });
  test('early processing refusal wins over a later POST timeout', () async {
    handler = (req) async {
      client.notify({'fileId': _id, 'error': 'private'});
      await Future<void>.delayed(Duration.zero);
      throw TimeoutException('private');
    };
    await expectLater(
      repo.upload(UploadInput.fromPath(source.path), 17),
      _failsWith(UploadIssue.processing),
    );
    expect(db.writes, 0);
  });
  test(
    'photo requires a string token and rejects errors even on HTTP 200',
    () async {
      final photo = UploadInput(path: source.path, type: MaxAttachType.photo);
      for (final body in [
        '',
        'not a token',
        '{"fileId":42}',
        '{"error_code":1,"token":"bad"}',
        '{"photos":{"9":{"token":false}}}',
      ]) {
        handler = (_) async => http.Response(body, 200);
        await expectLater(repo.upload(photo, 17), throwsA(isA<UploadError>()));
      }
      expect(db.writes, 0);
      handler =
          (_) async =>
              http.Response('{"photos":[{"token":"photo-fixture"}]}', 200);
      final confirmed = await repo.upload(photo, 17);
      expect(confirmed.token, 'photo-fixture');
      expect(db.writes, 1);
    },
  );
  test('FILE uses op 87 ID, early 136 and empty 200 without a token', () async {
    handler = (req) async {
      expect(req.method, 'POST');
      expect(req.headers['content-type'], 'application/pdf');
      expect(req.headers['content-range'], 'bytes 0-4/5');
      expect(
        req.headers['content-disposition'],
        'attachment; filename=${Uri.encodeComponent('план 1.pdf')}',
      );
      expect(req.bodyBytes, data);
      expect(req.followRedirects, isFalse);
      client.notify({'fileId': _id});
      await Future<void>.delayed(Duration.zero);
      expect(db.writes, 0);
      return http.Response('', 200);
    };
    final result = await repo.upload(UploadInput.fromPath(source.path), 17);
    expect(client.uploads.single.$1, 87);
    expect(client.uploads.single.$2, {'count': 1});
    expect(db.writes, 1);
    expect(result.toServerPayload(), {'_type': 'FILE', 'fileId': _id});
  });
  test(
    'encrypted FILE preserves opaque name and bytes, waits for late 136',
    () async {
      client.ticket['token'] = 'ignored';
      const name = 'DM-16984.darkm';
      final input = UploadInput(
        path: source.path,
        type: MaxAttachType.file,
        fileName: name,
        mimeType: 'application/octet-stream',
      );
      handler = (req) async {
        expect(req.headers['content-type'], 'application/octet-stream');
        expect(
          req.headers['content-disposition'],
          'attachment; filename=$name',
        );
        expect(req.bodyBytes, data);
        Timer(const Duration(milliseconds: 10), () {
          expect(db.writes, 0);
          client.notify({'fileId': '$_id'});
        });
        return http.Response('', 201, headers: {'range': 'bytes 0-4/5'});
      };
      final result = await repo.upload(input, 17);
      expect(result.token, isNull);
      expect(result.fileName, name);
      expect(result.toServerPayload(), {'_type': 'FILE', 'fileId': _id});
      expect(db.writes, 1);
    },
  );
  test(
    'unrelated 136 and even a token in the response cannot confirm FILE',
    () async {
      handler = (_) async {
        client.notify({'videoId': _id, 'audioId': _id, 'fileId': 7});
        return http.Response('{"fileId":7,"token":"fake"}', 200);
      };
      await expectLater(
        repo.upload(UploadInput.fromPath(source.path), 17),
        _failsWith(UploadIssue.timeout),
      );
      expect(db.writes, 0);
    },
  );
  test(
    'error in 136, truncated POST, and lost connection all stop FILE',
    () async {
      final input = UploadInput.fromPath(source.path);
      for (final mode in ['error', 'partial', 'closed']) {
        handler = (_) async {
          client.notify({
            'fileId': _id,
            if (mode == 'error') 'error': 'failed',
          });
          if (mode == 'closed') await client.close();
          return http.Response(
            '',
            200,
            headers: {if (mode == 'partial') 'range': '0-3'},
          );
        };
        final issue = switch (mode) {
          'error' => UploadIssue.processing,
          'partial' => UploadIssue.incomplete,
          _ => UploadIssue.connection,
        };
        await expectLater(repo.upload(input, 17), _failsWith(issue));
      }
      expect(db.writes, 0);
    },
  );
  test(
    'untrusted endpoint, missing fileId or empty file never reach POST',
    () async {
      handler = (_) async => fail('unexpected upload');
      final input = UploadInput.fromPath(source.path);
      client.ticket['url'] = 'https://max.ru.invalid/doc';
      await expectLater(
        repo.upload(input, 17),
        _failsWith(UploadIssue.invalidTicket),
      );
      client.ticket['url'] = 'https://upload.oneme.ru/doc';
      client.ticket.remove('fileId');
      await expectLater(
        repo.upload(input, 17),
        _failsWith(UploadIssue.invalidTicket),
      );
      await source.writeAsBytes([]);
      await expectLater(
        repo.upload(input, 17),
        _failsWith(UploadIssue.missing),
      );
      expect(client.uploads.length, 2);
      expect(db.writes, 0);
    },
  );
  for (final clip in [false, true]) {
    test(
      'VIDEO uses op 82 and videoId notification, video message = $clip',
      () async {
        client.ticket.remove('fileId');
        client.ticket.addAll({'videoId': _id, 'token': 'video-fixture'});
        handler = (req) async {
          expect(req.headers['content-type'], 'video/mp4');
          expect(req.bodyBytes, data);
          client.notify({'videoId': _id});
          return http.Response('', 200);
        };
        final result = await repo.upload(
          UploadInput(
            path: source.path,
            fileName: 'movie.mp4',
            mimeType: 'video/mp4',
            type: clip ? MaxAttachType.videoMsg : MaxAttachType.video,
            durationMs: 1250,
          ),
          17,
        );
        expect(client.uploads.single.$1, 82);
        expect(client.uploads.single.$2, {
          'count': 1,
          if (clip) 'type': 1,
          if (clip) 'uploaderType': 0,
        });
        expect(result.toServerPayload(), {
          '_type': 'VIDEO',
          'videoId': _id,
          'token': 'video-fixture',
          'duration': 1250,
          if (clip) 'videoType': 1,
        });
        expect(db.writes, 1);
      },
    );
  }
}
