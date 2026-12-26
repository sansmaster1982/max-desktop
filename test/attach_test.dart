import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';

void main() {
  group('MaxAttach', () {
    test('photo server payload is minimal {_type, photoToken}', () {
      // Реальный MAX (c60.java + dbd.java) шлёт для ФОТО ровно _type+photoToken,
      // без size/width/baseUrl — сервер достаёт их по токену.
      final a = MaxAttach(
        type: MaxAttachType.photo,
        status: MaxAttachStatus.uploaded,
        token: 'abc',
        size: 1024,
        width: 320,
        height: 240,
      );
      final payload = a.toServerPayload();
      expect(payload['_type'], 'PHOTO');
      expect(payload['photoToken'], 'abc');
      expect(payload.containsKey('token'), isFalse);
      expect(payload.containsKey('size'), isFalse);
      expect(payload.containsKey('width'), isFalse);
    });

    test('fromServer builds display url from baseUrl with &fn=w_720', () {
      final a = MaxAttach.fromServer({
        '_type': 'PHOTO',
        'baseUrl': 'https://i.oneme.ru/p.jpg?token=xyz',
        'width': 800,
        'height': 600,
      });
      expect(a.type, MaxAttachType.photo);
      expect(a.downloadUrl, 'https://i.oneme.ru/p.jpg?token=xyz&fn=w_720');
      expect(a.width, 800);
    });

    test('fromServer prefers explicit photoUrl over baseUrl', () {
      final a = MaxAttach.fromServer({
        '_type': 'PHOTO',
        'photoUrl': 'https://i.oneme.ru/direct.jpg',
        'baseUrl': 'https://i.oneme.ru/p.jpg?token=xyz',
      });
      expect(a.downloadUrl, 'https://i.oneme.ru/direct.jpg');
    });

    test('Photo links skip unsafe, empty or encrypted aliases', () {
      for (final type in ['PHOTO', 'STICKER']) {
        final a = MaxAttach.fromServer({
          'type': type,
          'photoUrl': 'http://i.oneme.ru/insecure',
          'downloadUrl': 'https://i.oneme.ru/test.darkm?x=1',
          'url': 'https://i.oneme.ru/photo.jpg',
          'previewUrl': '',
          'thumbnailUrl': 'https://evil.example/preview',
          'thumbnail': 'https://i.oneme.ru/small',
        });
        expect(a.downloadUrl, 'https://i.oneme.ru/photo.jpg');
        expect(a.thumbnailUrl, 'https://i.oneme.ru/small');
      }
      final explicit = MaxAttach.fromServer({
        'type': 'PHOTO',
        'baseUrl': 'https://i.oneme.ru/c?fn=w_480',
        'downloadUrl': 'https://i.oneme.ru/full',
        'photoId': '123',
      });
      expect(explicit.fileId, 123);
      expect(explicit.downloadUrl, 'https://i.oneme.ru/full');
      expect(explicit.thumbnailUrl, 'https://i.oneme.ru/c?fn=w_480');
    });

    test('fromServer recognises type and token aliases', () {
      final a = MaxAttach.fromServer({
        '_type': 'VIDEO',
        'token': 'tok',
        'fileId': 42,
        'duration': 5000,
      });
      expect(a.type, MaxAttachType.video);
      expect(a.token, 'tok');
      expect(a.fileId, 42);
      expect(a.durationMs, 5000);
      expect(a.status, MaxAttachStatus.uploaded);
    });

    test('unknown type falls back to FILE', () {
      final a = MaxAttach.fromServer({'_type': 'UNKNOWN_FUTURE_TYPE'});
      expect(a.type, MaxAttachType.file);
    });

    test(
      'audio and video preserve playback metadata separately from posters',
      () {
        final audio = MaxAttach.fromServer({
          '_type': 'AUDIO',
          'audioId': 42,
          'audioUrl': 'https://a.oneme.ru/a',
          'mime': 'audio/ogg',
          'durationMs': 3210,
        });
        expect(audio.fileId, 42);
        expect(audio.downloadUrl, 'https://a.oneme.ru/a');
        expect(audio.mimeType, 'audio/ogg');
        expect(audio.durationMs, 3210);
        final clip = MaxAttach.fromServer({
          '_type': 'VIDEO',
          'videoType': 1,
          'videoId': 123,
          'url': 'https://v.oneme.ru/video',
          'photoUrl': 'https://i.oneme.ru/poster',
        });
        expect(clip.type, MaxAttachType.videoMsg);
        expect(clip.fileId, 123);
        expect(clip.thumbnailUrl, 'https://i.oneme.ru/poster');
        expect(clip.downloadUrl, 'https://v.oneme.ru/video');
        final video = MaxAttach.fromServer({
          '_type': 'VIDEO',
          'baseUrl': 'https://v.oneme.ru/base',
        });
        expect(video.downloadUrl, 'https://v.oneme.ru/base');
        expect(video.thumbnailUrl, isNull);
      },
    );

    test('MAX string IDs and dimensions survive a database round trip', () {
      final voice = MaxAttach.fromServer({
        'type': 'audio',
        'audioId': '9007199254740993',
        'fileId': 23,
        'duration': '8123',
        'size': '2097152',
        'audioUrl': 'https://a.oneme.ru/clip',
      });
      final cached = MaxAttach.fromDbRow(voice.toDbMap());
      expect(cached.fileId, 9007199254740993);
      expect(cached.size, 2097152);
      expect(cached.durationMs, 8123);
      expect(cached.downloadUrl, 'https://a.oneme.ru/clip');
      final video = MaxAttach.fromServer({
        '_type': 'VIDEO',
        'videoType': '1',
        'videoId': '-981',
        'durationMs': '6300',
        'width': '480',
        'height': '360',
      });
      expect(video.type, MaxAttachType.videoMsg);
      expect(video.fileId, -981);
      expect(video.width, 480);
      expect(video.height, 360);
      expect(video.durationMs, 6300);
      final envelope = MaxAttach.fromServer({
        '_type': 'FILE',
        'fileId': '123',
        'name': 'DM-1.darkm',
        'size': '9876',
      });
      expect(envelope.type, MaxAttachType.file);
      expect(envelope.fileId, 123);
      expect(envelope.fileName, 'DM-1.darkm');
    });

    test('Malformed fields never discard an audio URL or use a poster ID', () {
      for (final value in [
        null,
        '0x0B',
        '5e1',
        '90071992547409931234',
        1.2,
        0,
      ]) {
        final audio = MaxAttach.fromServer({
          '_type': 'AUDIO',
          'audioId': value,
          'photoId': 9,
          'size': '-100',
          'width': false,
          'height': double.nan,
          'duration': 'invalid',
          'durationMs': '8000',
          'downloadUrl': 'https://a.oneme.ru/fallback',
        });
        expect(audio.fileId, isNull);
        expect(audio.size, isNull);
        expect(audio.width, isNull);
        expect(audio.height, isNull);
        expect(audio.durationMs, 8000);
        expect(audio.downloadUrl, 'https://a.oneme.ru/fallback');
      }
    });

    test('db roundtrip', () {
      final a = MaxAttach(
        type: MaxAttachType.audio,
        status: MaxAttachStatus.uploading,
        durationMs: 7777,
        progress: 0.42,
      );
      final m = a.toDbMap();
      final back = MaxAttach.fromDbRow({...m, 'rowid_pk': 1});
      expect(back.type, MaxAttachType.audio);
      expect(back.status, MaxAttachStatus.uploading);
      expect(back.durationMs, 7777);
      expect(back.progress, closeTo(0.42, 1e-9));
    });
  });
}
