import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Synchronous platform primitives for the v1 message worker isolate only.
/// Pass the exact UTF-8 bytes, including NULs, whitespace and combining marks.
abstract final class NativeMessageKey {
  static const rounds = 600000;
  static const size = 32;
  static bool get supported =>
      Platform.isWindows || Platform.isIOS || Platform.isMacOS;

  /// Returns null if the OS provider is unavailable. Authentication always
  /// happens once in the caller, after key derivation has succeeded.
  static Uint8List? derive(Uint8List password, Uint8List salt) {
    if (!supported || password.isEmpty || salt.length != 16) return null;
    final length = password.length + salt.length + size;
    final buffer = calloc<Uint8>(length);
    final bytes = buffer.asTypedList(length);
    try {
      bytes.setAll(0, password);
      bytes.setAll(password.length, salt);
      final nonce = buffer + password.length;
      final output = nonce + salt.length;
      final ok =
          Platform.isWindows
              ? _windows(buffer, password.length, nonce, output)
              : _apple(buffer, password.length, nonce, output);
      if (!ok) return null;
      return Uint8List.fromList(output.asTypedList(size));
    } on ArgumentError {
      // dart:ffi reports a missing shared library or symbol as ArgumentError.
      return null;
    } finally {
      bytes.fillRange(0, length, 0);
      calloc.free(buffer);
    }
  }

  static bool _apple(
    Pointer<Uint8> pass,
    int length,
    Pointer<Uint8> salt,
    Pointer<Uint8> output,
  ) {
    // Public CommonCrypto API in libSystem on iOS and macOS.
    final derive = DynamicLibrary.process().lookupFunction<
      Int32 Function(
        Uint32,
        Pointer<Uint8>,
        Size,
        Pointer<Uint8>,
        Size,
        Uint32,
        Uint32,
        Pointer<Uint8>,
        Size,
      ),
      int Function(
        int,
        Pointer<Uint8>,
        int,
        Pointer<Uint8>,
        int,
        int,
        int,
        Pointer<Uint8>,
        int,
      )
    >('CCKeyDerivationPBKDF');
    const pbkdf2 = 2, hmacSha512 = 5;
    return derive(
          pbkdf2,
          pass,
          length,
          salt,
          16,
          hmacSha512,
          rounds,
          output,
          size,
        ) ==
        0;
  }

  static bool _windows(
    Pointer<Uint8> pass,
    int length,
    Pointer<Uint8> salt,
    Pointer<Uint8> output,
  ) {
    final library = DynamicLibrary.open('bcrypt.dll');
    try {
      final open = library.lookupFunction<
        Int32 Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
        ),
        int Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
        )
      >('BCryptOpenAlgorithmProvider');
      final close = library.lookupFunction<
        Int32 Function(Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int)
      >('BCryptCloseAlgorithmProvider');
      final derive = library.lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint8>,
          Uint32,
          Uint64,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptDeriveKeyPBKDF2');
      return using((arena) {
        final handle = arena<Pointer<Void>>();
        final algorithm = 'SHA512'.toNativeUtf16(allocator: arena);
        const hmac = 0x8; // BCRYPT_ALG_HANDLE_HMAC_FLAG
        if (open(handle, algorithm, nullptr, hmac) != 0) return false;
        try {
          return derive(
                handle.value,
                pass,
                length,
                salt,
                16,
                rounds,
                output,
                size,
                0,
              ) ==
              0;
        } finally {
          close(handle.value, 0);
        }
      });
    } finally {
      library.close();
    }
  }
}
