import 'dart:typed_data';

// Bound memory even for malformed attachments masquerading as short recordings.
const maxAdtsVoiceBytes = 8 * 1024 * 1024;
const _samplesPerFrame = 1024;
const _rates = [
  96000,
  88200,
  64000,
  48000,
  44100,
  32000,
  24000,
  22050,
  16000,
  12000,
  11025,
  8000,
  7350,
];

int _frameLength(Uint8List bytes, int i) =>
    ((bytes[i + 3] & 3) << 11) | (bytes[i + 4] << 3) | (bytes[i + 5] >> 5);

/// record_android 1.5.2 can wrap MediaCodec's BUFFER_FLAG_CODEC_CONFIG
/// output in an ADTS header. AudioSpecificConfig is decoder metadata, not
/// an audio sample. Only skip a matching leading config followed by a whole
/// frame of the same format. Never scan for a sync word inside audio data.
Uint8List withoutAdtsConfig(Uint8List bytes) {
  if (bytes.length < 17 ||
      bytes[0] != 0xff ||
      bytes[1] != 0xf9 ||
      bytes[2] >> 6 != 1 ||
      bytes[6] != 0xfc) {
    return bytes;
  }
  final n = _frameLength(bytes, 0);
  if (n != 9 && n != 12) return bytes;
  final rate = (bytes[2] >> 2) & 15;
  final channels = ((bytes[2] & 1) << 2) | (bytes[3] >> 6);
  if (rate >= _rates.length || (channels != 1 && channels != 2)) return bytes;
  final config = (2 << 11) | (rate << 7) | (channels << 3);
  if ((bytes[7] << 8 | bytes[8]) != config) return bytes;
  // Some encoders append the sync extension indicating SBR absent.
  if (n == 12 && (bytes[9] != 0x56 || bytes[10] != 0xe5 || bytes[11] != 0)) {
    return bytes;
  }
  if (n + 7 >= bytes.length ||
      bytes[n] != 0xff ||
      bytes[n + 1] != bytes[1] ||
      bytes[n + 2] != bytes[2] ||
      bytes[n + 3] >> 6 != channels ||
      (bytes[n + 6] & 3) != 0) {
    return bytes;
  }
  final next = _frameLength(bytes, n);
  if (next <= 7 || n + next > bytes.length) return bytes;
  return Uint8List.sublistView(bytes, n);
}

/// Give players a seek table and a duration for raw AAC voice notes.
/// Only the playback copy is repackaged. AAC packets are never re-encoded.
/// Unsupported or incomplete ADTS streams stay with the platform decoder.
Uint8List? wrapAdtsVoice(Uint8List input) {
  const header = 7;
  if (input.length <= header || input.length > maxAdtsVoiceBytes) return null;
  input = withoutAdtsConfig(input);
  final version = input[1];
  final format = input[2];
  final frequency = (format >> 2) & 15;
  final channels = ((format & 1) << 2) | (input[3] >> 6);
  // AAC-LC, no CRC, one block per frame. The sample rate must fit 16.16.
  if ((version & 0xf7) != 0xf1 ||
      format >> 6 != 1 ||
      frequency >= _rates.length ||
      _rates[frequency] > 65535 ||
      (channels != 1 && channels != 2)) {
    return null;
  }
  final sizes = <int>[];
  for (var i = 0; i < input.length;) {
    if (sizes.length >= 65536 ||
        input.length - i < header ||
        input[i] != 0xff ||
        input[i + 1] != version ||
        input[i + 2] != format ||
        input[i + 3] >> 6 != channels ||
        (input[i + 6] & 3) != 0) {
      return null;
    }
    final length = _frameLength(input, i);
    if (length <= header || length > input.length - i) return null;
    sizes.add(length - header);
    i += length;
  }

  final rate = _rates[frequency];
  final duration = sizes.length * _samplesPerFrame;
  final audioConfig = (2 << 11) | (frequency << 7) | (channels << 3);
  // One audio track, one contiguous chunk. Only stsz grows with packet count.
  final audioBytes = input.length - sizes.length * header;
  final out = _M4a(audioBytes + 1024 + sizes.length * 4);
  out.box('ftyp', () {
    out.text('M4A ');
    out.words([0x200]);
    out.text('M4A isomiso2mp41');
  });
  late final int chunk;
  out.box('mdat', () {
    chunk = out.offset;
    var pos = 0;
    for (final size in sizes) {
      out.bytes.setRange(out.offset, out.offset + size, input, pos + header);
      out.offset += size;
      pos += header + size;
    }
  });
  const matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000];
  out.box('moov', () {
    out.full('mvhd', [
      0,
      0,
      rate,
      duration,
      0x10000,
      0x01000000,
      0,
      0,
      ...matrix,
      0,
      0,
      0,
      0,
      0,
      0,
      2,
    ]);
    out.box('trak', () {
      out.full('tkhd', [
        0,
        0,
        1,
        0,
        duration,
        0,
        0,
        0,
        0x01000000,
        ...matrix,
        0,
        0,
      ], flags: 7);
      out.box('mdia', () {
        out.full('mdhd', [0, 0, rate, duration, 0x55c40000]); // und
        out.box('hdlr', () {
          out.words([0, 0]);
          out.text('soun');
          out.words([0, 0, 0]);
          out.text('SoundHandler\x00');
        });
        out.box('minf', () {
          out.full('smhd', [0]);
          out.box('dinf', () {
            out.box('dref', () {
              out.words([0, 1]);
              out.full('url ', [], flags: 1); // Self-contained data.
            });
          });
          out.box('stbl', () {
            out.box('stsd', () {
              out.words([0, 1]);
              out.box('mp4a', () {
                out.words([0, 1, 0, 0, (channels << 16) | 16, 0, rate << 16]);
                out.box('esds', () {
                  out.words([0]);
                  out.write([
                    3, 25, 0, 1, 0, // ES_Descriptor
                    4, 17, 0x40, 0x15, // MPEG-4 Audio, audio stream
                    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // Unknown buffer/bitrate
                    5, 2, audioConfig >> 8, audioConfig & 255,
                    6, 1, 2,
                  ]);
                });
              });
            });
            out.full('stts', [1, sizes.length, _samplesPerFrame]);
            out.full('stsc', [1, 1, sizes.length, 1]);
            out.box('stsz', () {
              out.words([0, 0, sizes.length]);
              out.words(sizes);
            });
            out.full('stco', [1, chunk]);
          });
        });
      });
    });
  });
  return Uint8List.sublistView(out.bytes, 0, out.offset);
}

class _M4a {
  _M4a(int capacity) : bytes = Uint8List(capacity);

  final Uint8List bytes;
  late final _data = ByteData.sublistView(bytes);
  int offset = 0;

  void words(List<int> values) {
    for (final value in values) {
      _data.setUint32(offset, value);
      offset += 4;
    }
  }

  void text(String value) => write(value.codeUnits);

  void write(List<int> values) {
    bytes.setAll(offset, values);
    offset += values.length;
  }

  void box(String type, void Function() body) {
    final start = offset;
    offset += 4;
    text(type);
    body();
    _data.setUint32(start, offset - start);
  }

  void full(String type, List<int> values, {int flags = 0}) {
    box(type, () => words([flags, ...values]));
  }
}
