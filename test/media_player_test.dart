import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/attachment_uri.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/ui/widgets/account_image.dart';
import 'package:maxim_messenger/ui/widgets/media_player.dart';
import 'package:path/path.dart' as p;

void main() {
  test('image cache keys belong to one owner and one signed URL', () {
    const url = 'https://a.oneme.ru/photo?sig=sample';
    final first = accountImageKey(7, url);
    expect(first, isNotNull);
    expect(first, isNot(contains('sample')));
    expect(accountImageKey(7, url), first);
    expect(accountImageKey(8, url), isNot(first));
    expect(accountImageKey(7, '$url&size=2'), isNot(first));
    expect(accountImageKey(null, url), isNull);
    expect(accountImageKey(0, url), isNull);
  });

  test('media origins require HTTPS, a trusted hostname and no user info', () {
    for (final value in [
      'http://a.oneme.ru/audio',
      'https://127.0.0.1/audio',
      'https://oneme.ru.invalid/audio',
      'https://evilmax.ru/audio',
      'https://user@video.oneme.ru/clip',
      'https://@video.oneme.ru/clip',
      'https://max.ru:8080/a',
      'https://a.max.ru/#fragment',
      'https://a%2Emax.ru/a',
      'https://a..max.ru/a',
      'https://a.max.ru/test.darkm',
      'https://a.max.ru/video m.mp4',
      'file:///tmp/video.mp4',
      'content://local/clip',
    ]) {
      expect(trustedMediaUri(value), isNull, reason: value);
      if (!value.endsWith('.darkm')) {
        expect(trustedAttachmentUri(value), isNull, reason: value);
      }
    }
    expect(
      trustedMediaUri('https://a.oneme.ru:443/test?x=1')?.host,
      'a.oneme.ru',
    );
  });

  test('sealed files are transferable but never playable by URL', () {
    const url = 'https://a.oneme.ru/upload/DM-0.darkm?sig=test';
    expect(trustedAttachmentUri(url)?.path, '/upload/DM-0.darkm');
    expect(trustedMediaUri(url), isNull);
  });

  test('alternate playback URLs use the same host and format guards', () {
    for (final field in ['downloadUrl', 'baseUrl']) {
      const allowed = 'https://a.oneme.ru/clip.aac';
      expect(mediaPlaybackUri({field: allowed}), Uri.parse(allowed));
      for (final denied in [
        'https://untrusted.invalid/audio',
        'http://a.oneme.ru/audio',
        'https://a.oneme.ru/playlist.m3u8?token=test',
        'https://a.oneme.ru/clip.DARKM',
      ]) {
        expect(mediaPlaybackUri({field: denied}), isNull);
      }
    }
  });

  test('choose progressive MP4 without using untrusted hosts or playlists', () {
    final video = mediaPlaybackUri({
      'MP4_1080': 'https://arbitrary.invalid/clip',
      'MP4_720': 'https://video.okcdn.ru/clip',
      'url': 'https://video.max.ru/fallback',
    });
    expect(video?.host, 'video.okcdn.ru');
    expect(
      mediaPlaybackUri({'url': 'https://video.oneme.ru/stream.m3u8'}),
      isNull,
    );
    expect(
      isEncryptedMedia(
        const MaxAttach(type: MaxAttachType.video, fileName: 'secret.DARKM'),
      ),
      isTrue,
    );
  });

  test('only accept files in the app media directory', () async {
    final base = await Directory.systemTemp.createTemp('maxim-player-test-');
    addTearDown(() => base.delete(recursive: true));
    final root = await Directory(p.join(base.path, 'media')).create();
    final file = await File(p.join(root.path, 'аудио.ogg')).create();
    final outside = await File(p.join(base.path, 'outside.mp4')).create();
    expect(await localMediaFile(file.path, root), isNotNull);
    expect(await localMediaFile(outside.path, root), isNull);
    expect(
      await localMediaFile(p.join(root.path, '..', 'outside.mp4'), root),
      isNull,
    );
    if (!Platform.isWindows) {
      final link = await Link(p.join(root.path, 'alias')).create(outside.path);
      expect(await localMediaFile(link.path, root), isNull);
    }
  });
}
