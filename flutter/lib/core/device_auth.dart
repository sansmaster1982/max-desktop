import 'package:flutter/services.dart';
import 'package:local_auth/error_codes.dart' as auth_error;
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart'
    show AndroidAuthMessages;

enum DeviceAuthResult { verified, canceled, unavailable, failed }

abstract class DeviceAuth {
  Future<DeviceAuthResult> verify(String reason);
}

/// The OS selects a configured method, including the device PIN or passcode.
/// No credentials or successful results are kept by MAXIM here.
class SystemDeviceAuth implements DeviceAuth {
  const SystemDeviceAuth([this._auth]);

  final LocalAuthentication? _auth;

  // The system prompt is shared by all callers. A second operation must
  // never receive the verification result of a different action.
  static bool _promptOpen = false;

  @override
  Future<DeviceAuthResult> verify(String reason) async {
    if (_promptOpen || reason.trim().isEmpty) return DeviceAuthResult.failed;
    _promptOpen = true;
    try {
      final auth = _auth ?? LocalAuthentication();
      // PIN-only devices can be supported without any enrolled biometrics.
      if (!await auth.isDeviceSupported()) return DeviceAuthResult.unavailable;
      final verified = await auth.authenticate(
        localizedReason: reason,
        // The reason is already localized. Avoid the plugin's English
        // "biometric required" subtitle when a PIN can also be used.
        authMessages: const [
          AndroidAuthMessages(signInTitle: 'MAXIM', biometricHint: ''),
        ],
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: false,
          sensitiveTransaction: true,
          useErrorDialogs: false,
        ),
      );
      return verified ? DeviceAuthResult.verified : DeviceAuthResult.canceled;
    } on MissingPluginException {
      return DeviceAuthResult.unavailable;
    } on PlatformException catch (error) {
      return switch (error.code) {
        auth_error.passcodeNotSet ||
        auth_error.notEnrolled ||
        auth_error.notAvailable ||
        auth_error.otherOperatingSystem ||
        'NoHardware' => DeviceAuthResult.unavailable,
        _ => DeviceAuthResult.failed,
      };
    } catch (_) {
      return DeviceAuthResult.failed;
    } finally {
      _promptOpen = false;
    }
  }
}
