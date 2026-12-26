import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../state/providers.dart';
import 'account_card.dart';
import 'device_qr_scanner.dart';

/// The camera is only a reader. Approval happens on a separate screen.
class DeviceQrAction extends ConsumerStatefulWidget {
  const DeviceQrAction({
    super.key,
    required this.onRefresh,
    this.enabled = true,
    this.scannerBuilder,
  });

  final VoidCallback onRefresh;
  final bool enabled;
  final WidgetBuilder? scannerBuilder;

  @override
  ConsumerState<DeviceQrAction> createState() => _DeviceQrActionState();
}

class _DeviceQrActionState extends ConsumerState<DeviceQrAction> {
  bool _open = false;

  void _notice(String message) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _begin() async {
    if (_open || !widget.enabled) return;
    final client = ref.read(maxClientProvider);
    final login = client.callSession;
    final owner = client.myProfileId;
    if (login == null || owner == null || owner <= 0) {
      _notice(
        uiText("Нет связи с MAX. Дождитесь подключения и попробуйте снова."),
      );
      return;
    }
    setState(() => _open = true);
    try {
      if (!client.canApproveDeviceQr) {
        await showDialog<void>(
          context: context,
          builder:
              (ctx) => AlertDialog(
                title: Text(uiText("Нужен мобильный сеанс")),
                scrollable: true,
                content: Text(
                  uiText(
                    "В веб-сеансе нельзя подтвердить вход на другом устройстве.\n\nОткройте MAX на телефоне. Подойдёт и MAXIM, если в нём сохранился мобильный сеанс. Выберите «Настройки» → «Устройства» → «Сканировать QR-код».",
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(uiText("Понятно")),
                  ),
                ],
              ),
        );
        return;
      }
      final code = await Navigator.of(context).push<DeviceQrCode>(
        MaterialPageRoute(
          builder: widget.scannerBuilder ?? (_) => const DeviceQrScanner(),
        ),
      );
      if (!mounted ||
          code == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      bool current() =>
          mounted &&
          identical(client, ref.read(maxClientProvider)) &&
          identical(login, client.callSession) &&
          owner == client.myProfileId &&
          client.canApproveDeviceQr;
      if (!current() ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        _notice(DeviceQrError.changed.message);
        return;
      }
      final result = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder:
            (_) => _ConfirmDevice(
              code: code,
              account:
                  maskedAccountPhone(client) ??
                  uiText("профиль {0}", [profileCheckCode(owner)]),
              connection: client.connectionState,
              current: current,
              approve:
                  (allowed) => client.approveDeviceQr(
                    code,
                    login: login,
                    owner: owner,
                    canSend: allowed,
                  ),
            ),
      );
      if (!mounted || result == null || !current()) return;
      _notice(result);
      widget.onRefresh();
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(maxClientProvider);
    return StreamBuilder<MaxConnectionState>(
      stream: client.connectionState,
      builder: (context, snapshot) {
        final web = MaxClient.callSessionLabel(client.callSession) == 'WEB';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: widget.enabled && !_open ? _begin : null,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: Text(
                  uiText("Сканировать QR-код"),
                  textAlign: TextAlign.center,
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                web
                    ? uiText(
                      "В веб-сеансе нельзя подтвердить вход на другом устройстве.",
                    )
                    : uiText(
                      "Отсканируйте код с экрана своего компьютера или второго телефона, чтобы войти в MAX.",
                    ),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

typedef _Approve = Future<void> Function(bool Function() allowed);

class _ConfirmDevice extends StatefulWidget {
  const _ConfirmDevice({
    required this.code,
    required this.account,
    required this.connection,
    required this.current,
    required this.approve,
  });
  final DeviceQrCode code;
  final String account;
  final Stream<MaxConnectionState> connection;
  final bool Function() current;
  final _Approve approve;

  @override
  State<_ConfirmDevice> createState() => _ConfirmDeviceState();
}

class _ConfirmDeviceState extends State<_ConfirmDevice>
    with WidgetsBindingObserver {
  late final Timer _expiry;
  late final StreamSubscription<MaxConnectionState> _connection;
  bool _sending = false;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _expiry = Timer(
      widget.code.remaining,
      () => _invalidate(DeviceQrError.expired),
    );
    _connection = widget.connection.listen((_) {
      if (!widget.current()) _invalidate(DeviceQrError.changed);
    });
  }

  @override
  void dispose() {
    _cancelled = true;
    _expiry.cancel();
    _connection.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _invalidate(null);
  }

  void _invalidate(DeviceQrError? reason) {
    if (!mounted || _cancelled) return;
    _cancelled = true;
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(
        context,
        _sending ? DeviceQrError.unknown.message : reason?.message,
      );
    }
  }

  bool _allowed() =>
      mounted &&
      !_cancelled &&
      ModalRoute.of(context)?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      widget.current() &&
      widget.code.remaining > Duration.zero;

  Future<void> _confirm() async {
    if (_sending || _cancelled) return;
    if (!_allowed()) {
      _invalidate(DeviceQrError.changed);
      return;
    }
    setState(() => _sending = true);
    String message;
    try {
      await widget.approve(_allowed);
      message = uiText(
        "MAX принял подтверждение. Завершите вход на другом устройстве.",
      );
    } on DeviceQrError catch (e) {
      message = e.message;
    } catch (_) {
      message = DeviceQrError.unknown.message;
    }
    if (!mounted || _cancelled || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _cancelled = true;
    Navigator.pop(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_sending,
      child: AlertDialog(
        scrollable: true,
        icon: const Icon(Icons.devices_rounded, size: 34),
        title: Text(uiText("Разрешить вход на другом устройстве?")),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              uiText("Аккаунт MAX · {0}", [widget.account]),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Text(
              uiText(
                "Устройство получит доступ к вашим чатам. Подтверждайте только код, который вы сами открыли на своём устройстве.",
              ),
            ),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    Text(
                      widget.code.fingerprint,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      uiText(
                        "Если на втором устройстве тоже MAXIM, сверьте этот код.",
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _sending ? null : () => _invalidate(null),
            child: Text(uiText("Отмена")),
          ),
          FilledButton(
            onPressed: _sending ? null : _confirm,
            child: Text(
              _sending ? uiText("Проверяем…") : uiText("Разрешить вход"),
            ),
          ),
        ],
      ),
    );
  }
}
