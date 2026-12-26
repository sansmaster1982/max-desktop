import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';

// Regenerate offline with python -B tool/dark_message_vectors.py.
const _phrase = ' ключ e\u0301 🔑 ';
const _plain = '\ufeffПривет, Max! 🌐\n';
const _text =
    'AQEAAQIDBAUGBwgJCgsMDQ4PAAECAwQFBgcICQoLkT8k8tTzmjkP69/dnUvK'
    'NczjQNz8EDNZT2pnsexflYabG8aefcEOT09Zgw==';
const _doc =
    'AQMUFRYXGBkaGxwdHh8gISIjFBUWFxgZGhscHR4f6yc3xEojQ4eDMFY13ilF'
    'vds94Bw/UenmrhD+P7H7yGykvA==';
const _png =
    'AQIoKSorLC0uLzAxMjM0NTY3KCkqKywtLi8wMTIzHq7gFMhHOYYIwLcd1l3sxxwGOYMfNK18dcOh';
const _legacy =
    'AQI8PT4/QEFCQ0RFRkdISUpLPD0+P0BBQkNERUZHobu59dLRNXK+aVKb3kA/X5HUjGL+K+gnildV';
final _body = Uint8List.fromList([0, 1, 254, 255]);

void main() {
  group('Dark Message v1', () {
    test(
      'Python text accepts URL-safe Base64, missing padding and line breaks',
      () async {
        final wrapped = _text
            .replaceAll('/', '_')
            .replaceAll('=', '')
            .replaceFirst('QID', 'QI\r\nD');
        expect(await DarkMessage.decryptText(wrapped, _phrase), _plain);
      },
    );

    test('Python document in Base64 with BOM and binary suffix', () async {
      final binary = Uint8List.fromList([...base64Decode(_doc), 13, 10, 9, 32]);
      final encoded = base64Encode(binary);
      final wrapped = utf8.encode(' \ufeff$encoded\n');
      final file = await DarkMessage.decryptDocument(wrapped, _phrase);
      expect(file.name, 'тест.bin');
      expect(file.data, _body);
      await expectLater(
        DarkMessage.validateEnvelope(binary, _phrase),
        throwsFormatException,
      );
    });

    test('mobile raw images and legacy desktop images', () async {
      final png = await DarkMessage.decryptDocument(
        base64Decode(_png),
        _phrase,
      );
      expect(png.name, 'image.png');
      expect(png.data, [137, 80, 78, 71, 13, 10, 26, 10, 97, 98, 99]);
      final jpg = await DarkMessage.decryptDocument(
        base64Decode(_legacy),
        _phrase,
      );
      expect(jpg.name, 'image.jpg');
      expect(jpg.data, [255, 216, 255, 97, 98, 99]);
    });

    test('Dart text and document use v1 framing and decrypt intact', () async {
      final text = await DarkMessage.encryptText(_plain, _phrase);
      final packet = await DarkMessage.encryptDocument(
        r'C:\out\тест.bin',
        _body,
        _phrase,
      );
      expect(base64Decode(text).sublist(0, 2), [1, 1]);
      expect(packet.sublist(0, 2), [1, 3]);
      expect(packet.length, base64Decode(_doc).length);
      expect(await DarkMessage.decryptText(text, _phrase), _plain);
      final file = await DarkMessage.decryptDocument(packet, _phrase);
      expect(file.name, 'тест.bin');
      expect(file.data, _body);
      if (Platform.environment['DARK_MESSAGE_PYTHON']
          case final String python) {
        final result = await Process.run(python, [
          '-B',
          'tool/dark_message_vectors.py',
          text,
          base64Encode(packet),
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }
    });

    test(
      'suggested filename normalizes and avoids reserved device names',
      () async {
        final packet = await DarkMessage.encryptDocument(
          '../ＣＯＮ.txt',
          _body,
          _phrase,
        );
        final file = await DarkMessage.decryptDocument(packet, _phrase);
        expect(file.name, '_CON.txt');
      },
    );

    test(
      'relay checks authenticated contents and rejects malformed tags',
      () async {
        final packet = base64Decode(_doc);
        await DarkMessage.validateEnvelope(packet, _phrase);
        packet.last ^= 1;
        await expectLater(
          DarkMessage.validateEnvelope(packet, _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.decryptText(_text, _phrase.trim()),
          throwsFormatException,
        );
      },
    );

    test(
      'reject invalid types, lengths, UTF-16, Base64 and empty phrase',
      () async {
        await expectLater(
          DarkMessage.encryptText('x', ''),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.encryptText('\ud800', _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.decryptText(_doc, _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.decryptText('%41$_text', _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.decryptDocument(Uint8List(45), _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.encryptDocument('Я' * 32768, _body, _phrase),
          throwsFormatException,
        );
        await expectLater(
          DarkMessage.validateEnvelope(utf8.encode(_doc), _phrase),
          throwsFormatException,
        );
      },
    );
  });
}
