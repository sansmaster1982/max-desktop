import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../state/message_settings.dart';

class MessageSettingsScreen extends ConsumerWidget {
  const MessageSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final background = dark ? const Color(0xff0f0f12) : const Color(0xfff1f3f7);

    Widget option(
      NotifierProvider<MessageSetting, bool> provider,
      String title,
      String description,
    ) => SwitchListTile.adaptive(
      title: Text(title),
      subtitle: Text(description),
      value: ref.watch(provider),
      onChanged: (enabled) async {
        final saved = await ref.read(provider.notifier).setEnabled(enabled);
        if (!saved && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                uiText(
                  "Не удалось сохранить настройку. Она действует до перезапуска.",
                ),
              ),
            ),
          );
        }
      },
    );

    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        title: Text(uiText("Сообщения")),
        backgroundColor: background,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Material(
                color: dark ? colors.surfaceContainerHighest : Colors.white,
                borderRadius: BorderRadius.circular(20),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    option(
                      sendOnEnterProvider,
                      uiText("Отправка по вводу"),
                      uiText(
                        "Клавиша Enter отправляет сообщение вместо переноса строки.",
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    option(
                      showTypingProvider,
                      uiText("Показывать, что я печатаю"),
                      uiText(
                        "В чатах с Dark Message собеседник никогда не видит, что вы печатаете.",
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
