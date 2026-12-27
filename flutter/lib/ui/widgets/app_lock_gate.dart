import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/strings.dart';
import '../../state/device_protection.dart';

/// Outside the Navigator, including dialogs, share targets and nested routes.
/// On cold start do not even mount the session until access is granted.
class AppLockGate extends ConsumerStatefulWidget {
  const AppLockGate({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate>
    with WidgetsBindingObserver {
  bool _started = false;
  bool _prompted = false;
  bool _inactive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.detached) {
      _inactive = state == AppLifecycleState.inactive;
      ref.read(deviceProtectionProvider).lifecycle(state);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final policy = ref.read(deviceProtectionProvider);
    policy.lifecycle(state);
    final inactive = state == AppLifecycleState.inactive;
    if (_inactive != inactive) {
      _inactive = inactive;
      if (policy.appLock) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final policy = ref.watch(deviceProtectionProvider);
    // Cover the task switcher on phones, including before the paused event.
    final cover =
        policy.appLock &&
        _inactive &&
        defaultTargetPlatform != TargetPlatform.windows;
    final hidden = policy.obscured || cover;
    if (!hidden) {
      _started = true;
      _prompted = false;
    } else if (!_prompted && policy.locked && policy.canPrompt && !cover) {
      _prompted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !identical(ref.read(deviceProtectionProvider), policy)) {
          return;
        }
        if (policy.canPrompt && policy.locked) {
          unawaited(policy.unlock());
        } else {
          _prompted = false;
        }
      });
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_started)
          Offstage(
            offstage: hidden,
            child: ExcludeFocus(
              excluding: hidden,
              child: TickerMode(enabled: !hidden, child: widget.child),
            ),
          ),
        if (hidden) _LockPanel(policy: policy),
      ],
    );
  }
}

class _LockPanel extends StatelessWidget {
  const _LockPanel({required this.policy});
  final DeviceProtection policy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = policy.error;
    final waiting = !policy.ready && !policy.failed;
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 54,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text('MAXIM', style: theme.textTheme.headlineSmall),
                  const SizedBox(height: 24),
                  if (error != null && !waiting)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        error,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  if (waiting || policy.busy)
                    const CircularProgressIndicator()
                  else if (policy.failed)
                    FilledButton(
                      onPressed: policy.load,
                      child: Text(uiText('Повторить')),
                    )
                  else if (policy.locked)
                    FilledButton.icon(
                      onPressed: policy.canPrompt ? policy.unlock : null,
                      icon: const Icon(Icons.lock_open_rounded),
                      label: Text(uiText('Разблокировать MAXIM')),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
