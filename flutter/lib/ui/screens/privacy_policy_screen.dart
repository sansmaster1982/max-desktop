import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/strings.dart';
import 'privacy_copy.g.dart';
import 'privacy_ios_copy.g.dart';

const _iosPagesPublished = bool.fromEnvironment('MAXIM_IOS_PAGES_PUBLISHED');
const _iosSupport =
    'https://github.com/sansmaster1982/max-desktop/blob/main/docs/ios/support.md';
const _iosPolicy =
    'https://github.com/sansmaster1982/max-desktop/blob/main/docs/ios/privacy.md';
const _androidPolicy =
    'https://github.com/sansmaster1982/max-desktop/blob/main/docs/android/privacy.md';
bool get _preferRussian => uiLanguage == 'ru' || uiLanguage == 'be';

Future<void> showIosSupport(BuildContext context) {
  const email = 'support@darkmsg.ru';
  FocusScope.of(context).unfocus();
  return showDialog<void>(
    context: context,
    builder:
        (context) => AlertDialog(
          scrollable: true,
          title: Text(uiText('Поддержка MAXIM')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SelectableText(email),
              const SizedBox(height: 12),
              TextButton.icon(
                icon: const Icon(Icons.email_outlined),
                label: Text(uiText('Написать письмо')),
                onPressed: () => _Body._open(context, 'mailto:$email'),
              ),
              if (_iosPagesPublished)
                TextButton.icon(
                  key: const Key('onlineIosSupport'),
                  icon: const Icon(Icons.open_in_new),
                  label: Text(uiText('Открыть на GitHub')),
                  onPressed:
                      () => _Body._open(
                        context,
                        '$_iosSupport'
                        '${_preferRussian ? '' : '#maxim-for-ios-support'}',
                      ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(uiText('Закрыть')),
            ),
          ],
        ),
  );
}

/// The full text is available offline, including before sign-in.
class PrivacyPolicyScreen extends StatefulWidget {
  const PrivacyPolicyScreen({super.key});

  static void open(BuildContext context) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyScreen()),
    );
  }

  @override
  State<PrivacyPolicyScreen> createState() => _PrivacyPolicyScreenState();
}

class _PrivacyPolicyScreenState extends State<PrivacyPolicyScreen> {
  bool _russian = _preferRussian;

  @override
  Widget build(BuildContext context) {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final sections =
        ios
            ? (_russian ? privacyIosRU : privacyIosEN)
            : (_russian ? privacyRU : privacyEN);
    final policyUrl =
        ios
            ? '$_iosPolicy${_russian ? '' : '#maxim-for-ios-privacy-policy'}'
            : '$_androidPolicy${_russian ? '' : '#maxim-for-android-privacy-policy'}';
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(uiText('Политика конфиденциальности'))),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.language_rounded),
                      label: Text(_russian ? 'English' : 'Русский'),
                      onPressed: () => setState(() => _russian = !_russian),
                    ),
                    if (!ios || _iosPagesPublished)
                      TextButton.icon(
                        key: const Key('onlinePrivacyPolicy'),
                        icon: const Icon(Icons.open_in_new),
                        label: Text(
                          _russian ? 'Открыть на GitHub' : 'Open on GitHub',
                        ),
                        onPressed: () => _Body._open(context, policyUrl),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Semantics(
                  header: true,
                  child: Text(
                    sections.first.title,
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                _Body(sections.first),
                const SizedBox(height: 12),
                for (final section in sections.skip(1))
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(section.title),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [_Body(section)],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body(this.section);

  final PrivacySection section;

  static Future<void> _open(BuildContext context, String address) async {
    try {
      if (await launchUrl(
        Uri.parse(address),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } on Exception {
      // A device may lack a browser or a mail app. Keep the address copyable.
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Text(uiText('Не удалось открыть ссылку')),
            content: SelectableText(
              address.replaceFirst(RegExp('^mailto:'), ''),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(uiText('Закрыть')),
              ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final paragraph in section.paragraphs)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: SelectableText(
            paragraph,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(height: 1.45),
          ),
        ),
      for (final link in section.links.entries)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _open(context, link.value),
            icon: Icon(
              link.value.startsWith('mailto:')
                  ? Icons.email_outlined
                  : Icons.open_in_new,
              size: 19,
            ),
            label: Text(link.key),
          ),
        ),
      const SizedBox(height: 8),
    ],
  );
}
