import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

const windowsPcmLimit = 44100 * 2 * 301;

typedef _Encode =
    Uint32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32);
typedef _DartEncode = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int);

/// The Windows recorder provides mono PCM16. Keep the usual voice.aac wire
/// and retry format, including for protected messages. No temporary file.
Future<Uint8List> encodeWindowsVoice(Uint8List pcm) async {
  try {
    if (pcm.isEmpty || pcm.length.isOdd || pcm.length > windowsPcmLimit) {
      throw const FormatException();
    }
    return await Isolate.run(() => _encode(pcm));
  } finally {
    pcm.fillRange(0, pcm.length, 0);
  }
}

Uint8List _encode(Uint8List pcm) {
  final encode = DynamicLibrary.executable()
      .lookupFunction<_Encode, _DartEncode>('MaximEncodeVoice');
  // 96 kbps + ADTS headers, padding and encoder delay.
  final capacity = pcm.length ~/ 5 + 16384;
  return using((arena) {
    final input = arena<Uint8>(pcm.length);
    final output = arena<Uint8>(capacity);
    final samples = input.asTypedList(pcm.length);
    final audio = output.asTypedList(capacity);
    try {
      samples.setAll(0, pcm);
      final length = encode(input, pcm.length, output, capacity);
      if (length < 7 ||
          length > capacity ||
          audio[0] != 0xff ||
          (audio[1] & 0xf6) != 0xf0) {
        throw const FormatException();
      }
      return audio.sublist(0, length);
    } finally {
      samples.fillRange(0, samples.length, 0);
      audio.fillRange(0, audio.length, 0);
      pcm.fillRange(0, pcm.length, 0);
    }
  });
}
