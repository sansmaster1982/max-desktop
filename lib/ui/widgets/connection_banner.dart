import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../state/connection_controller.dart';
import '../../state/mobile_link.dart';
import '../../state/providers.dart';

/// Узкий баннер, который виден когда транспорт не в `connected`.
class ConnectionBanner extends ConsumerWidget {
  const ConnectionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stateAsync = ref.watch(connectionStateProvider);
    if (stateAsync.isLoading && !stateAsync.hasValue) {
      return const SizedBox.shrink();
    }
    final state = stateAsync.valueOrNull ?? MaxConnectionState.disconnected;
    final link = ref.watch(mobileLinkProvider).valueOrNull;
    if (link == MobileLink.lost) return _Status(uiText("Ожидание сети"));
    if (link == MobileLink.blocked) {
      return _Status(uiText("Android ограничил доступ к сети"));
    }
    return switch (state) {
      MaxConnectionState.connected => const SizedBox.shrink(),
      MaxConnectionState.connecting => _Status(
        uiText("Подключение…"),
        showSpinner: true,
      ),
      MaxConnectionState.disconnected => _Status(uiText("Нет соединения")),
      MaxConnectionState.loginPaused => _Status(
        uiText("MAX отклонил подключение. Автоповтор остановлен."),
        onRetry: ref.read(maxClientProvider).retryConnection,
      ),
      MaxConnectionState.reconnecting => _RetryBanner(
        client: ref.watch(maxClientProvider),
      ),
    };
  }
}

class _RetryBanner extends StatefulWidget {
  const _RetryBanner({required this.client});
  final MaxClient client;

  @override
  State<_RetryBanner> createState() => _RetryBannerState();
}

class _RetryBannerState extends State<_RetryBanner> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    // Ожидание и попытка подключения имеют одно состояние в потоке.
    // Читаем время у транспорта, чтобы учесть и паузу приложения, и новый срок.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = widget.client.retryInSeconds;
    if (seconds == 0) {
      return _Status(uiText("Переподключение…"), showSpinner: true);
    }
    final reason =
        widget.client.lastDisconnectReason ?? uiText("Нет соединения");
    if (seconds < 0) return _Status(reason);
    return _Status(uiText("{0}. Повтор через {1} с", [reason, seconds]));
  }
}

class _Status extends StatelessWidget {
  const _Status(this.label, {this.showSpinner = false, this.onRetry});
  final String label;
  final bool showSpinner;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (showSpinner) ...[
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(scheme.onErrorContainer),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    color: scheme.onErrorContainer,
                    fontSize: 13,
                  ),
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(width: 8),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onErrorContainer,
                  ),
                  onPressed: onRetry,
                  child: Text(uiText("Повторить")),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
