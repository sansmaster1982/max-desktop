import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/strings.dart';
import '../../state/device_protection.dart';

String get _deviceMethod => switch (defaultTargetPlatform) {
  TargetPlatform.windows => uiText('Windows Hello или PIN-код Windows'),
  TargetPlatform.iOS => uiText('Face ID, Touch ID или код устройства'),
  _ => uiText('Отпечаток пальца, лицо или код устройства'),
};

class AppLockSettingsScreen extends StatelessWidget {
  const AppLockSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return Scaffold(
      appBar: AppBar(title: Text(uiText('Блокировка MAXIM'))),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: _ProtectionPanel(
                builder:
                    (state) => Column(
                      children: [
                        SwitchListTile.adaptive(
                          key: const ValueKey('appLockSwitch'),
                          title: Text(uiText('Подтверждать вход в MAXIM')),
                          subtitle: Text(_deviceMethod),
                          value: state.appLock,
                          onChanged: state.busy ? null : state.setAppLock,
                        ),
                        if (state.appLock) ...[
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          _ChoiceTile<int>(
                            title: uiText('После сворачивания'),
                            current: state.timeoutSeconds,
                            options: {
                              for (final delay in DeviceProtection.delays)
                                delay:
                                    delay == 0
                                        ? uiText('Сразу')
                                        : uiText('Через {0} мин', [
                                          delay ~/ 60,
                                        ]),
                            },
                            onChanged:
                                state.busy ? null : state.setTimeoutSeconds,
                          ),
                        ],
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

class DarkResumeSettings extends StatelessWidget {
  const DarkResumeSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _ProtectionPanel(
      builder:
          (state) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile.adaptive(
                key: const ValueKey('darkResumeSwitch'),
                title: Text(
                  uiText('Подтверждать повторное включение шифрования'),
                ),
                subtitle: Text(_deviceMethod),
                value: state.confirmResume,
                onChanged: state.busy ? null : state.setConfirmResume,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: Text(
                  uiText(
                    'Для всех чатов на этом устройстве. В отдельном чате можно выбрать другое правило.',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
    );
  }
}

class DarkResumePreference extends StatelessWidget {
  const DarkResumePreference({super.key, required this.binding});

  final String binding;

  @override
  Widget build(BuildContext context) {
    return _ProtectionPanel(
      inline: true,
      builder: (state) {
        final inherited =
            state.confirmResume ? uiText('Включено') : uiText('Выключено');
        return _ChoiceTile<bool?>(
          inline: true,
          title: uiText('Подтверждение в этом чате'),
          current: state.overrideFor(binding),
          options: {
            null: '${uiText("Как в настройках")} · $inherited',
            true: uiText('Всегда подтверждать'),
            false: uiText('Без подтверждения'),
          },
          onChanged:
              state.busy ? null : (value) => state.setOverride(binding, value),
        );
      },
    );
  }
}

/// The controls always reflect confirmed storage, even while an OS prompt is open.
class _ProtectionPanel extends ConsumerWidget {
  const _ProtectionPanel({required this.builder, this.inline = false});

  final Widget Function(DeviceProtection) builder;
  final bool inline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final state = ref.watch(deviceProtectionProvider);
    final colors = Theme.of(context).colorScheme;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.failed)
          TextButton.icon(
            icon: const Icon(Icons.refresh_rounded),
            label: Text(uiText('Ошибка настроек. Повторить')),
            onPressed: state.busy ? null : state.load,
          )
        else if (!state.ready)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(uiText('Проверка настроек…')),
          )
        else
          builder(state),
        if (state.error case final error?)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: EdgeInsets.all(inline ? 4 : 16),
              child: Text(error, style: TextStyle(color: colors.error)),
            ),
          ),
      ],
    );
    if (inline) return content;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}

class _ChoiceTile<T> extends StatelessWidget {
  const _ChoiceTile({
    required this.title,
    required this.current,
    required this.options,
    required this.onChanged,
    this.inline = false,
  });

  final String title;
  final T current;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;
  final bool inline;

  Future<void> _choose(BuildContext context) async {
    // Return the entry so that dismissing the dialog is distinct from
    // explicitly choosing null (inherit the default).
    final selected = await showDialog<MapEntry<T, String>>(
      context: context,
      builder:
          (dialog) => SimpleDialog(
            title: Text(title),
            children: [
              for (final entry in options.entries)
                ListTile(
                  selected: entry.key == current,
                  title: Text(entry.value),
                  trailing:
                      entry.key == current
                          ? const Icon(Icons.check_rounded)
                          : null,
                  onTap: () => Navigator.of(dialog).pop(entry),
                ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => Navigator.of(dialog).pop(),
                  child: Text(uiText('Отмена')),
                ),
              ),
            ],
          ),
    );
    if (selected != null &&
        selected.key != current &&
        context.mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      onChanged?.call(selected.key);
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: inline ? EdgeInsets.zero : null,
    enabled: onChanged != null,
    title: Text(title),
    subtitle: Text(options[current]!),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onChanged == null ? null : () => _choose(context),
  );
}
