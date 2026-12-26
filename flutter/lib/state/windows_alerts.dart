import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import 'message_settings.dart';

/// Device-local and off until an explicit opt-in has been restored.
final windowsAlertsProvider = NotifierProvider<MessageSetting, bool>(
  () => MessageSetting('maxim_windows_taskbar_v1', defaultValue: false),
);

const _channel = MethodChannel('maxim/local_alerts');

/// The original, content-free taskbar flash remains device-wide. Consent to
/// banners, sound and text previews must never transfer to another profile.
final windowsNotificationsProvider = NotifierProvider.family<
  WindowsNotificationSettings,
  WindowsNotifications,
  int
>(WindowsNotificationSettings.new);

class WindowsNotifications {
  const WindowsNotifications({
    this.banner = false,
    this.sound = false,
    this.preview = false,
  });

  final bool banner;
  final bool sound;
  final bool preview;

  bool get showText => banner && preview;

  WindowsNotifications copyWith({bool? banner, bool? sound, bool? preview}) =>
      WindowsNotifications(
        banner: banner ?? this.banner,
        sound: sound ?? this.sound,
        preview: (banner ?? this.banner) && (preview ?? this.preview),
      );
}

class WindowsNotificationSettings
    extends FamilyNotifier<WindowsNotifications, int> {
  static const _storage = FlutterSecureStorage();
  static const _off = WindowsNotifications();
  bool _disposed = false;
  bool _changed = false;
  bool _saving = false;
  String get _key => 'maxim_windows_notifications_v1_$arg';

  @override
  WindowsNotifications build(int arg) {
    ref.onDispose(() => _disposed = true);
    if (arg > 0) unawaited(_restore());
    return _off;
  }

  Future<void> _restore() async {
    try {
      final saved = await _storage.read(key: _key);
      if (_disposed ||
          _changed ||
          saved == null ||
          !RegExp(r'^[01]{3}$').hasMatch(saved)) {
        return;
      }
      state = WindowsNotifications(
        banner: saved[0] == '1',
        sound: saved[1] == '1',
        preview: saved[0] == '1' && saved[2] == '1',
      );
    } catch (_) {
      // A locked or damaged store must never enable an alert.
    }
  }

  Future<bool> save(WindowsNotifications next) async {
    if (_saving || _disposed || arg <= 0) return false;
    _saving = true;
    _changed = true;
    // Apply restrictions immediately. Opt-ins take effect only after saving.
    state = WindowsNotifications(
      banner: state.banner && next.banner,
      sound: state.sound && next.sound,
      preview: state.showText && next.showText,
    );
    try {
      await _storage.write(
        key: _key,
        value:
            [
              next.banner,
              next.sound,
              next.showText,
            ].map((flag) => flag ? '1' : '0').join(),
      );
      if (!_disposed) state = next.copyWith();
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving = false;
    }
  }
}

bool get windowsInBackground {
  final state = WidgetsBinding.instance.lifecycleState;
  return state == AppLifecycleState.inactive ||
      state == AppLifecycleState.hidden;
}

/// The repository only supplies a preview after validating the chat's policy.
/// The native channel never receives account identifiers or sender names.
Future<void> signalWindowsMessage({
  required bool enabled,
  WindowsNotifications options = const WindowsNotifications(),
  String? preview,
}) async {
  if (!windowsInBackground) return;
  if (!options.banner && !options.sound) {
    if (enabled) await _signal('show');
    return;
  }
  await _signal('show', <String, Object>{
    'flash': enabled,
    'sound': options.sound,
    if (options.banner)
      'body':
          options.showText && preview != null && preview.isNotEmpty
              ? preview
              : uiText('Новое сообщение'),
  });
}

Future<void> clearWindowsAlert() => _signal('clear');

Future<void> _signal(String action, [Object? arguments]) async {
  try {
    // The native handler replies synchronously. In particular, do not start
    // timers while a ProviderScope is being torn down during a profile switch.
    await _channel.invokeMethod<void>(action, arguments);
  } catch (_) {
    // The runner can already be closing. An alert never affects delivery.
  }
}
