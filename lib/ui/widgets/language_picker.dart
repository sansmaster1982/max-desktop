import 'package:flutter/material.dart';

import '../../l10n/language.dart';
import '../../l10n/strings.dart';

Future<void> pickAppLanguage(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final choice = await showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) {
      final colors = Theme.of(sheet).colorScheme;
      Widget option(String? code, String label) {
        final checked = code == appLanguage.value;
        return ListTile(
          key: ValueKey("locale-${code ?? 'system'}"),
          selected: checked,
          title: Text(label),
          trailing:
              checked ? Icon(Icons.check_rounded, color: colors.primary) : null,
          onTap: () => Navigator.pop(sheet, code ?? ''),
        );
      }

      return SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                uiText('Язык приложения'),
                style: Theme.of(sheet).textTheme.titleLarge,
              ),
            ),
            option(null, uiText('Как на устройстве')),
            const Divider(height: 1),
            for (final item in languageNames.entries)
              option(item.key, item.value),
          ],
        ),
      );
    },
  );
  if (choice == null) return;
  final saved = await appLanguage.select(choice.isEmpty ? null : choice);
  if (!saved && messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(content: Text(uiText('Не удалось сохранить язык.'))),
    );
  }
}
