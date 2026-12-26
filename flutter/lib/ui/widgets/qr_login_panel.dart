import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../state/session_controller.dart';

class QrLoginPanel extends StatelessWidget {
  const QrLoginPanel({
    super.key,
    required this.session,
    required this.cancel,
    required this.refresh,
    required this.passwordForm,
  });

  final SessionState session;
  final VoidCallback cancel;
  final VoidCallback refresh;
  final List<Widget> passwordForm;

  @override
  Widget build(BuildContext context) {
    final phase = session.qrPhase!;
    final theme = Theme.of(context);
    final waiting = phase == QrPhase.waiting;
    final stopping = phase == QrPhase.stopping;
    final checkCode =
        waiting ? DeviceQrCode.tryParse(session.qrLink)?.fingerprint : null;
    final heading = Text(
      phase == QrPhase.password
          ? uiText("Подтвердите вход")
          : uiText("Вход по QR-коду"),
      textAlign: TextAlign.center,
      style: theme.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.bold,
      ),
    );
    final details = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (waiting) ...[
          _TimeLeft(expires: session.qrExpires!),
          if (checkCode != null) ...[
            const SizedBox(height: 6),
            Text(
              uiText("Код сверки · {0}", [checkCode]),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Text(
            uiText(
              "На другом телефоне откройте MAX или MAXIM с сохранённым мобильным сеансом. Выберите «Настройки» → «Устройства» → «Сканировать QR-код».",
            ),
          ),
          const SizedBox(height: 8),
          Text(
            uiText(
              "Отсканируйте QR-код и подтвердите вход. В MAXIM сверьте коды на обоих экранах.",
            ),
          ),
          const SizedBox(height: 12),
          Text(
            uiText("Не пересылайте код и его снимок."),
            style: theme.textTheme.bodySmall,
          ),
        ] else if (phase == QrPhase.password)
          ...passwordForm
        else if (phase == QrPhase.failed) ...[
          Icon(
            Icons.qr_code_2,
            size: 56,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 16),
          Text(session.error!, textAlign: TextAlign.center),
          const SizedBox(height: 20),
          FilledButton(
            key: const ValueKey('refreshQrLogin'),
            onPressed: refresh,
            child: Text(
              uiText("Получить новый QR-код"),
              textAlign: TextAlign.center,
            ),
          ),
        ] else ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          Text(
            stopping
                ? uiText("Отменяем вход…")
                : phase == QrPhase.preparing
                ? uiText("Запрашиваем код у MAX…")
                : uiText("Проверяем вход…"),
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 12),
        TextButton(
          key: const ValueKey('cancelQrLogin'),
          onPressed: stopping ? null : cancel,
          child: Text(
            uiText("Другие способы входа"),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !stopping) cancel();
      },
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) {
              final wide =
                  waiting && box.maxWidth >= 530 && box.maxHeight < 520;
              final size = (wide ? box.maxHeight - 40 : box.maxWidth - 48)
                  .clamp(144.0, wide ? 224.0 : 280.0);
              final code =
                  waiting
                      ? Center(
                        child: SizedBox.square(
                          dimension: size,
                          child: QrImageView(
                            data: session.qrLink!,
                            backgroundColor: Colors.white,
                            padding: EdgeInsets.all(size * .09),
                            semanticsLabel: uiText(
                              "Одноразовый QR-код для входа в MAXIM",
                            ),
                          ),
                        ),
                      )
                      : null;
              final content = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  heading,
                  const SizedBox(height: 18),
                  if (!wide && code != null) ...[
                    code,
                    const SizedBox(height: 12),
                  ],
                  details,
                ],
              );
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    vertical: 16,
                    horizontal: 22,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? 720 : 416),
                    child:
                        wide
                            ? Row(
                              children: [
                                code!,
                                const SizedBox(width: 22),
                                Expanded(child: content),
                              ],
                            )
                            : content,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

// Rebuild the countdown only. The QR itself stays still for the scanner.
class _TimeLeft extends StatefulWidget {
  const _TimeLeft({required this.expires});
  final DateTime expires;
  @override
  State<_TimeLeft> createState() => _TimeLeftState();
}

class _TimeLeftState extends State<_TimeLeft> {
  late final Timer _ticker;
  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds =
        (widget.expires.difference(DateTime.now()).inMilliseconds / 1000)
            .ceil();
    return Text(
      seconds <= 0
          ? uiText("Срок действия кода истёк")
          : uiText("Код действует ещё {0} с", [seconds]),
      style: Theme.of(context).textTheme.titleSmall,
      textAlign: TextAlign.center,
    );
  }
}
