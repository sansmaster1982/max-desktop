import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/voice_container.dart';
import 'package:maxim_messenger/data/max/models/attach.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:path/path.dart' as p;

List<int> frame(
  List<int> payload, {
  int channels = 1,
  int rateIndex = 4,
  bool android = false,
}) {
  final length = payload.length + 7;
  return [
    0xff,
    android ? 0xf9 : 0xf1,
    0x40 | (rateIndex << 2),
    (channels << 6) | (length >> 11),
    (length >> 3) & 0xff,
    ((length & 7) << 5) | 31,
    0xfc,
    ...payload,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const monoConfig = [0x12, 0x08];
  const extended = [...monoConfig, 0x56, 0xe5, 0x00];
  final samples = [
    ...frame([1, 2, 3, 4], android: true),
    ...frame([5, 6, 7, 8], android: true),
  ];

  test('Only the leading matching Android codec config is omitted', () {
    for (final config in [monoConfig, extended]) {
      final original = [
        70,
        ...frame(config, android: true),
        ...samples,
        // The same bytes inside the stream must remain untouched.
        ...frame(config, android: true),
        71,
      ];
      final storage = Uint8List.fromList(original);
      final input = Uint8List.sublistView(storage, 1, storage.length - 1);
      final expected = Uint8List.fromList([
        ...samples,
        ...frame(config, android: true),
      ]);
      expect(withoutAdtsConfig(input), expected);
      final wrapped = wrapAdtsVoice(input)!;
      expect(wrapped, wrapAdtsVoice(expected)!);
      wrapped.fillRange(0, wrapped.length, 0);
      expect(storage, original);
    }
    final stereo = frame([9, 8, 7], channels: 2, rateIndex: 3, android: true);
    expect(
      withoutAdtsConfig(
        Uint8List.fromList([
          ...frame([0x11, 0x90], channels: 2, rateIndex: 3, android: true),
          ...stereo,
        ]),
      ),
      stereo,
    );
  });

  test('Never strip a lone, corrupt, mismatched or non-Android packet', () {
    final first = frame(monoConfig, android: true);
    final second = frame([1, 2, 3, 4], android: true);
    for (final source in <List<int>>[
      [],
      samples,
      first,
      [
        ...frame(monoConfig),
        ...frame([1, 2, 3, 4]),
      ],
      [
        ...frame([0x12, 0x10], android: true),
        ...samples,
      ], // stereo ASC
      [
        ...frame([0x11, 0x88], android: true),
        ...samples,
      ], // 48 kHz ASC
      [
        ...frame([0x12, 0x08, 0x56, 0xe5, 1], android: true),
        ...samples,
      ],
      [
        ...frame([...extended, 0], android: true),
        ...samples,
      ],
      [
        ...first,
        ...frame([1], channels: 2, android: true),
      ],
      [
        ...first,
        ...frame([1], rateIndex: 3, android: true),
      ],
      [
        ...first,
        ...frame([1]),
      ],
      [...first, ...frame([], android: true)],
      [...first, ...second]..[0] = 0,
      [...first, ...second]..[6] = 0xfd,
      [...first, ...second]..[first.length] = 0,
      [...first, ...second]..[first.length + 6] = 0xfd,
      for (var i = 0; i < second.length; i++) [...first, ...second.take(i)],
    ]) {
      final bytes = Uint8List.fromList(source);
      expect(withoutAdtsConfig(bytes), source);
      expect(bytes, source);
    }
    final unrelated = Uint8List.fromList([
      ...frame([0x12, 0x10], android: true),
      ...samples,
    ]);
    final packed = wrapAdtsVoice(unrelated)!;
    final data = ByteData.sublistView(packed);
    final offset = data.getUint32(0);
    expect(packed.sublist(offset + 8, offset + data.getUint32(offset)), [
      0x12,
      0x10,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
    ]);
  });

  test(
    'VoiceInput strips config before plain or encrypted storage',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final cache = await Directory.systemTemp.createTemp('maxim-voice-csd-');
      addTearDown(() => cache.delete(recursive: true));
      final chat = DarkChat(
        binding: () async => 'maxim_dm_v1_7_chat_17',
        cache: () async => cache,
      );
      addTearDown(chat.dispose);
      await chat.ready;
      for (final protected in [false, true]) {
        if (protected) await chat.configure(chat.revision, 'test secret');
        final original = [
          ...frame(protected ? extended : monoConfig, android: true),
          ...samples,
        ];
        final bytes = Uint8List.fromList(original);
        final voice = VoiceInput(
          bytes,
          protected: protected,
          milliseconds: 500,
        );
        expect(voice.bytes, samples);
        var sent = false;
        await chat.dispatch(
          revision: chat.revision,
          text: '',
          inputs: [voice],
          deliver: (text, files) async {
            final upload = files.single;
            expect((await cache.list().toList()).single.path, upload.path);
            if (protected) {
              expect(upload.type, MaxAttachType.file);
              expect(upload.path, endsWith('.darkm'));
              final clear = await chat.openFile(upload.path, chat.revision);
              expect(clear.name, 'voice.aac');
              expect(clear.data, samples);
            } else {
              expect(upload.type, MaxAttachType.audio);
              expect(upload.durationMs, 500);
              expect(await File(upload.path).readAsBytes(), samples);
            }
            sent = true;
          },
        );
        expect(sent, isTrue);
        expect(bytes, original);
        if (!protected) expect(await cache.list().isEmpty, isTrue);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('M4A body preserves every packet and the input remains untouched', () {
    final packets = [
      [11, 22, 33, 44],
      List.filled(3200, 88),
      [12, 13],
    ];
    final source = [for (final packet in packets) ...frame(packet)];
    final input = Uint8List.fromList(source);
    final output = wrapAdtsVoice(input)!;
    final data = ByteData.sublistView(output);
    final mdat = data.getUint32(0);
    expect(String.fromCharCodes(output, 4, 12), 'ftypM4A ');
    expect(String.fromCharCodes(output, mdat + 4, mdat + 8), 'mdat');
    expect(output.sublist(mdat + 8, mdat + data.getUint32(mdat)), [
      for (final packet in packets) ...packet,
    ]);
    expect(wrapAdtsVoice(output), isNull);
    output.fillRange(0, output.length, 0);
    expect(input, source);
  });

  test(
    'reject damaged, inconsistent and unsupported ADTS without partial output',
    () {
      final packet = frame([1, 2, 3, 4]);
      for (final malformed in <List<int>>[
        [],
        frame([]),
        frame([1], channels: 0),
        frame([1], channels: 3),
        frame([1], rateIndex: 0),
        frame([1], rateIndex: 15),
        [...packet]..[0] = 0xfe,
        [...packet]..[1] = 0xf0, // CRC
        [...packet]..[1] = 0xf3, // Wrong layer
        [...packet]..[2] = 0x10, // AAC Main
        [...packet]..[4] = 0xff,
        [...packet]..[6] = 0xfd, // Multiple blocks
        [
          ...packet,
          ...frame([1], channels: 2),
        ],
        [
          ...packet,
          ...frame([1], rateIndex: 3),
        ],
        [...packet, 0],
        for (int i = 1; i < packet.length; i++) [...packet, ...packet.take(i)],
        Uint8List(maxAdtsVoiceBytes + 1)..setAll(0, packet),
      ]) {
        expect(wrapAdtsVoice(Uint8List.fromList(malformed)), isNull);
      }
    },
  );

  test(
    'FFmpeg decodes synthetic ADTS and wrapped M4A to identical PCM',
    () async {
      final root = Directory.systemTemp.createTempSync('maxim-adts-test-');
      addTearDown(() => root.deleteSync(recursive: true));
      final raw = File(p.join(root.path, 'silence.aac'));
      final wrapped = File(p.join(root.path, 'wrapped.m4a'));
      Future<String> run(String exe, List<String> args) async {
        final result = await Process.run(exe, ['-v', 'error', ...args]);
        expect(result.exitCode, 0, reason: result.stderr as String);
        expect(result.stderr, '');
        return result.stdout as String;
      }

      Future<String> pcmHash(File file) => run('ffmpeg', [
        '-nostdin',
        '-xerror',
        '-i',
        file.path,
        '-map',
        '0:a:0',
        '-c:a',
        'pcm_s16le',
        '-f',
        'hash',
        '-',
      ]);

      for (final (rate, layout, channels) in [
        (44100, 'mono', 1),
        (48000, 'stereo', 2),
        (16000, 'mono', 1),
      ]) {
        await run('ffmpeg', [
          '-nostdin',
          '-y',
          '-f',
          'lavfi',
          '-i',
          'anullsrc=r=$rate:cl=$layout',
          '-t',
          '1',
          '-c:a',
          'aac',
          '-profile:a',
          'aac_low',
          '-f',
          'adts',
          raw.path,
        ]);
        wrapped.writeAsBytesSync(wrapAdtsVoice(raw.readAsBytesSync())!);
        final result = jsonDecode(
          await run('ffprobe', [
            '-show_entries',
            'stream=codec_name,profile,sample_rate,channels,duration,nb_frames',
            '-of',
            'json',
            wrapped.path,
          ]),
        );
        final stream = (result['streams'] as List).single;
        expect(stream['codec_name'], 'aac');
        expect(stream['profile'], 'LC');
        expect(stream['sample_rate'], '$rate');
        expect(stream['channels'], channels);
        final seconds = double.parse(stream['duration']);
        expect(seconds, inInclusiveRange(1.0, 1.14));
        expect(
          seconds,
          closeTo(int.parse(stream['nb_frames']) * 1024 / rate, 0.000001),
        );
        final reference = await pcmHash(raw);
        expect(await pcmHash(wrapped), reference);
        if (rate == 44100 && channels == 1) {
          // Reproduce record_android's ADTS variant with real AAC samples.
          final android = raw.readAsBytesSync();
          for (var i = 0; i < android.length;) {
            expect(android[i], 0xff);
            expect(android[i + 1], 0xf1);
            android[i + 1] = 0xf9;
            final length =
                ((android[i + 3] & 3) << 11) |
                (android[i + 4] << 3) |
                (android[i + 5] >> 5);
            expect(length, inInclusiveRange(8, android.length - i));
            i += length;
          }
          for (final config in [monoConfig, extended]) {
            final legacy = Uint8List.fromList([
              ...frame(config, android: true),
              ...android,
            ]);
            wrapped.writeAsBytesSync(wrapAdtsVoice(legacy)!);
            expect(await pcmHash(wrapped), reference);
          }
        }
      }
    },
    skip: Platform.environment['MAXIM_FFMPEG_TEST'] != '1',
  );
}
