import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart' show AuthMessages;
import 'package:maxim_messenger/core/device_auth.dart';

class _LocalAuth extends Fake implements LocalAuthentication {
  bool supported = true;
  Future<bool> Function() prompt = () async => true;
  String? reason;
  AuthenticationOptions? options;
  int count = 0;

  @override
  Future<bool> isDeviceSupported() async => supported;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<AuthMessages> authMessages = const [],
    AuthenticationOptions options = const AuthenticationOptions(),
  }) {
    count++;
    reason = localizedReason;
    this.options = options;
    return prompt();
  }
}

void main() {
  const reason = 'Подтвердите вход в MAXIM';
  late _LocalAuth os;
  late DeviceAuth auth;

  setUp(() {
    os = _LocalAuth();
    auth = SystemDeviceAuth(os);
  });

  test('allows a device PIN without requiring enrolled biometrics', () async {
    expect(await auth.verify(reason), DeviceAuthResult.verified);
    expect(os.reason, reason);
    expect(os.options!.biometricOnly, isFalse);
    expect(os.options!.stickyAuth, isFalse);
    expect(os.options!.sensitiveTransaction, isTrue);
    expect(os.options!.useErrorDialogs, isFalse);
  });

  test('never reuses an earlier verification after cancellation', () async {
    expect(await auth.verify(reason), DeviceAuthResult.verified);
    os.prompt = () async => false;
    expect(await auth.verify(reason), DeviceAuthResult.canceled);
    expect(os.count, 2);
  });

  test(
    'does not prompt on an unsupported device or with a blank reason',
    () async {
      expect(await auth.verify('  '), DeviceAuthResult.failed);
      os.supported = false;
      expect(await auth.verify(reason), DeviceAuthResult.unavailable);
      expect(os.count, 0);
    },
  );

  test(
    'missing plugins and unconfigured device protection deny access',
    () async {
      for (final error in [
        MissingPluginException(),
        PlatformException(code: 'NoHardware'),
        PlatformException(code: 'NotEnrolled'),
        PlatformException(code: 'PasscodeNotSet'),
        PlatformException(code: 'NotAvailable'),
      ]) {
        os.prompt = () async => throw error;
        expect(await auth.verify(reason), DeviceAuthResult.unavailable);
      }
    },
  );

  test(
    'lockout and platform errors fail closed and permit a fresh try',
    () async {
      for (final error in [
        PlatformException(code: 'LockedOut'),
        PlatformException(code: 'PermanentlyLockedOut'),
        PlatformException(code: 'unexpected'),
        StateError('plugin interrupted'),
      ]) {
        os.prompt = () async => throw error;
        expect(await auth.verify(reason), DeviceAuthResult.failed);
      }
      os.prompt = () async => true;
      expect(await auth.verify(reason), DeviceAuthResult.verified);
    },
  );

  test(
    'concurrent actions cannot share a single system confirmation',
    () async {
      final pending = Completer<bool>();
      os.prompt = () => pending.future;
      final first = auth.verify(reason);
      expect(
        await SystemDeviceAuth(os).verify('Включить шифрование'),
        DeviceAuthResult.failed,
      );
      pending.complete(true);
      expect(await first, DeviceAuthResult.verified);
      expect(os.count, 1);
    },
  );
}
