import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/data/max/models/chat_preview.dart';
import 'package:maxim_messenger/data/max/models/upload_input.dart';

Map<String, Object?> _notice(Object? message) => {
  '_type': 'CONTROL',
  'event': 'system',
  'message': message,
};

void main() {
  test(
    'contact introductions must be confirmed, standalone system notices',
    () {
      for (final message in [
        'Теперь в MAX! 👋 Напишите что-нибудь.',
        'Теперь в Макс! 👉 Напишите что-нибудь',
        'Теперь в MAX! 🙌🏻 Напишите что‑нибудь!',
        'Теперь в MAX',
      ]) {
        final notice = _notice(message);
        expect(chatPreview('', [notice]), message);
        expect(isContactJoinedNotice(null, [notice]), isTrue);
        expect(isContactJoinedNotice(message, []), isFalse);
        expect(isContactJoinedNotice('текст', [notice]), isFalse);
        expect(
          isContactJoinedNotice('', [
            notice,
            {'_type': 'PHOTO'},
          ]),
          isFalse,
        );
        expect(isDisplayMedia(notice), isFalse);
      }
      final nested = {
        '_type': 'CONTROL',
        'event': 'system',
        'content': {'message': 'Теперь в MAX!'},
      };
      expect(isContactJoinedNotice('', [nested]), isTrue);
      expect(chatPreview(null, [nested]), 'Теперь в MAX!');
      final other = _notice('Теперь в MAX! Новая функция');
      expect(isContactJoinedNotice('', [other]), isFalse);
      expect(chatPreview(null, [other]), other['message']);
    },
  );

  test('untrusted metadata is not used as message text', () {
    const message = 'Теперь в MAX!';
    for (final data in [
      {..._notice(message), 'event': 'other'},
      {..._notice(message), 'shortMessage': 42},
      {..._notice(null), 'shortMessage': message},
      _notice({'token': 'private'}),
      {'type': 'CONTROL', 'event': 'system', 'message': message},
    ]) {
      expect(isContactJoinedNotice('', [data]), isFalse);
      expect(chatPreview('', [data]), 'Системное сообщение');
    }
    expect(chatPreview({'token': 'private'}, null), isEmpty);
    expect(
      chatPreview('', [
        {'_type': 'UNKNOWN', 'token': 'private'},
      ]),
      'Неподдерживаемое сообщение',
    );
  });

  test(
    'media labels work across raw frames, local inputs and uploaded media',
    () {
      const labels = {
        MaxAttachType.audio: 'Голосовое сообщение',
        MaxAttachType.video: 'Видео',
        MaxAttachType.videoMsg: 'Видеосообщение',
        MaxAttachType.file: 'Файл',
        MaxAttachType.sticker: 'Стикер',
        MaxAttachType.photo: 'Фото',
      };
      for (final type in MaxAttachType.values) {
        for (final item in [
          {'_type': type.protocolName, 'name': 'private', 'token': 'private'},
          UploadInput(path: 'private', type: type),
          MaxAttach(type: type, token: 'private'),
        ]) {
          expect(isDisplayMedia(item), isTrue);
          expect(chatPreview('', [item]), labels[type]);
          expect(chatPreview('Подпись', [item]), 'Подпись');
        }
      }
      expect(
        chatPreview(null, [
          {'_type': 'VIDEO', 'videoType': 1},
        ]),
        'Видеосообщение',
      );
      expect(
        chatPreview(null, [
          {'_type': 'CALL'},
        ]),
        'Звонок',
      );
    },
  );

  test('Dark Message payloads and file metadata stay out of previews', () {
    final packet = 'AQE${'a' * 64}';
    const label = '🔒 Dark Message';
    expect(chatPreview(packet, null), label);
    expect(chatPreview(null, [_notice(packet)]), label);
    for (final file in const [
      {'_type': 'FILE', 'name': 'private.darkm'},
      UploadInput(path: 'p', type: MaxAttachType.file, fileName: 'p.DARKM'),
      MaxAttach(type: MaxAttachType.file, fileName: 'p.darkm'),
    ]) {
      expect(chatPreview('private', [file]), label);
    }
  });
}
