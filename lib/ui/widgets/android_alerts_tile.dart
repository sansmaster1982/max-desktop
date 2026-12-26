import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:maxim_messenger/l10n/strings.dart';

const _alerts = MethodChannel('maxim/local_alerts');

bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// This channel deliberately takes no message, conversation or account data.
Future<void> notifyBackgroundMessage() async {
  if (!_android ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) {
    return;
  }
  await _signal('show');
}

Future<void> clearBackgroundAlert() async {
  if (_android) await _signal('clear');
}

Future<void> _signal(String method) async {
  try {
    await _alerts
        .invokeMethod<void>(method)
        .timeout(const Duration(seconds: 2));
  } catch (_) {
    // The OS can detach the activity or revoke access at any time.
  }
}

class AndroidAlertsTile extends StatefulWidget {
  const AndroidAlertsTile({super.key});

  @override
  State<AndroidAlertsTile> createState() => _AndroidAlertsTileState();
}

class _AndroidAlertsTileState extends State<AndroidAlertsTile> {
  AppLifecycleListener? _lifecycle;
  bool _busy = false;
  bool _enabled = false;
  bool _blocked = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (!_android) return;
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    _busy = true;
    try {
      final value = await _alerts.invokeMethod<String>('state');
      _enabled = value == 'on' || value == 'blocked';
      _blocked = value == 'blocked';
      _failed = false;
    } catch (_) {
      _failed = true;
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _failed = false;
      if (value) {
        final permission = await Permission.notification.request();
        if (!mounted) return;
        _enabled =
            permission.isGranted &&
            await _alerts.invokeMethod<bool>('enable') == true;
        _blocked = !_enabled;
      } else {
        if (await _alerts.invokeMethod<bool>('disable') != true) {
          _failed = true;
          return;
        }
        _enabled = false;
        _blocked = false;
      }
    } catch (_) {
      _failed = true;
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _soundSettings() async {
    try {
      if (await _alerts.invokeMethod<bool>('soundSettings') == true) return;
    } catch (_) {
      // Some Android variants offer only application-level settings.
    }
    if (mounted) await _settings();
  }

  Future<void> _settings() async {
    try {
      if (await openAppSettings()) return;
    } catch (_) {
      // No settings activity is available on this device.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(uiText("Не удалось открыть настройки Android"))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_android) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_outlined),
          title: Text(uiText("Уведомления в фоне")),
          subtitle: Text(
            _failed
                ? uiText("Настройка временно недоступна")
                : _blocked
                ? uiText("Android блокирует уведомления MAXIM")
                : uiText(
                  "Только пока MAXIM свёрнут и на связи. Без имени и текста.",
                ),
          ),
          value: _enabled,
          onChanged: _busy || _failed ? null : _toggle,
        ),
        ListTile(
          leading: const Icon(Icons.volume_up_outlined),
          title: Text(uiText("Звук уведомлений")),
          subtitle: Text(uiText("Открыть настройки Android для MAXIM")),
          trailing: const Icon(Icons.open_in_new_rounded, size: 20),
          onTap: _busy ? null : _soundSettings,
        ),
        if (_blocked || _failed)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton(
              onPressed:
                  _busy
                      ? null
                      : _failed
                      ? _refresh
                      : _settings,
              child: Text(
                _failed ? uiText("Повторить") : uiText("Настройки Android"),
              ),
            ),
          ),
      ],
    );
  }
}
