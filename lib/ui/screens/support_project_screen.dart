import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/strings.dart';

// Optional public donation addresses. Build-time values are visible in the app.
const _wallets = [
  (
    ticker: 'BTC',
    network: 'Bitcoin',
    address: String.fromEnvironment('MAXIM_SUPPORT_BTC'),
  ),
  (
    ticker: 'ETH',
    network: 'Ethereum, ERC-20',
    address: String.fromEnvironment('MAXIM_SUPPORT_ETH'),
  ),
  (
    ticker: 'USDT',
    network: 'TRON, TRC-20',
    address: String.fromEnvironment('MAXIM_SUPPORT_USDT'),
  ),
];

class SupportProjectScreen extends StatelessWidget {
  const SupportProjectScreen({super.key});

  Future<void> _openProject(BuildContext context) async {
    final uri = Uri.parse(
      'https://github.com/sansmaster1982/max-desktop/blob/main/README.md',
    );
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // A browser may not be installed on this device.
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(uiText('Не удалось открыть ссылку'))));
  }

  Future<void> _copy(
    BuildContext context,
    String ticker,
    String address,
  ) async {
    String feedback;
    try {
      await Clipboard.setData(ClipboardData(text: address));
      feedback = '$ticker · ${uiText("Скопировано")}';
    } catch (_) {
      feedback = uiText('Не удалось скопировать адрес.');
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(feedback)));
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final wallets = _wallets.where((wallet) => wallet.address.trim().isNotEmpty);
    return Scaffold(
      appBar: AppBar(title: Text(uiText('Поддержать проект'))),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
              children: [
                Text(
                  uiText(
                    'Перевод добровольный. Все функции MAXIM доступны без оплаты.',
                  ),
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 8),
                if (wallets.isEmpty)
                  OutlinedButton.icon(
                    onPressed: () => _openProject(context),
                    icon: const Icon(Icons.open_in_new),
                    label: Text(uiText('Открыть на GitHub')),
                  )
                else
                  Text(
                    uiText(
                      'Скопируйте адрес и проверьте сеть в кошельке перед отправкой.',
                    ),
                  ),
                const SizedBox(height: 20),
                for (final wallet in wallets)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    color: colors.surfaceContainerHighest,
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${wallet.ticker} · ${wallet.network}',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SelectableText(
                            wallet.address,
                            textDirection: TextDirection.ltr,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontFamily: 'monospace',
                              height: 1.45,
                            ),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton.icon(
                              key: ValueKey('copy-${wallet.ticker}'),
                              onPressed:
                                  () => _copy(
                                    context,
                                    wallet.ticker,
                                    wallet.address,
                                  ),
                              icon: const Icon(Icons.copy_rounded, size: 18),
                              label: Text(
                                '${uiText("Копировать")} ${wallet.ticker}',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
