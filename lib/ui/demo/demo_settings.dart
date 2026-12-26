import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../widgets/max_avatar.dart';
import 'demo_profile.dart';

enum _Audience {
  everyone,
  contacts,
  nobody;

  String get label => switch (this) {
    _Audience.everyone => uiText('Все'),
    _Audience.contacts => uiText('Контакты'),
    _Audience.nobody => uiText('Никто'),
  };

  bool includes(bool contact) =>
      this == everyone || (this == contacts && contact);
}

/// Owned by one visit to DemoHome. No account settings or device storage.
class DemoSettings extends ChangeNotifier {
  String _name = uiText('Алексей');
  String _about = '';
  bool _hidePreviews = false;
  bool _sendOnEnter = true;
  bool _previewAsContact = true;
  _Audience _phone = _Audience.contacts;
  _Audience _online = _Audience.contacts;

  String get name => _name;
  String get about => _about;
  bool get hidePreviews => _hidePreviews;
  bool get sendOnEnter => _sendOnEnter;

  void _update({
    String? name,
    String? about,
    bool? hidePreviews,
    bool? sendOnEnter,
    bool? previewAsContact,
    _Audience? phone,
    _Audience? online,
  }) {
    _name = name ?? _name;
    _about = about ?? _about;
    _hidePreviews = hidePreviews ?? _hidePreviews;
    _sendOnEnter = sendOnEnter ?? _sendOnEnter;
    _previewAsContact = previewAsContact ?? _previewAsContact;
    _phone = phone ?? _phone;
    _online = online ?? _online;
    notifyListeners();
  }

  @override
  void dispose() {
    _name = _about = '';
    super.dispose();
  }
}

class DemoSettingsPanel extends StatelessWidget {
  const DemoSettingsPanel({
    super.key,
    required this.settings,
    required this.profile,
  });

  final DemoSettings settings;
  final DemoProfile profile;

  Future<void> _edit(BuildContext context) async {
    var name = settings.name;
    var about = settings.about;
    final save = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, refresh) => Dialog(
                  insetPadding: const EdgeInsets.all(16),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          uiText('Редактировать профиль'),
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 20),
                        TextFormField(
                          key: const Key('demoName'),
                          initialValue: settings.name,
                          maxLength: 59,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(labelText: uiText('Имя')),
                          onChanged:
                              (value) => refresh(() => name = value.trim()),
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          key: const Key('demoAbout'),
                          initialValue: settings.about,
                          maxLength: 400,
                          minLines: 2,
                          maxLines: 4,
                          textCapitalization: TextCapitalization.sentences,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(
                            labelText: uiText('О себе'),
                          ),
                          onChanged: (value) => about = value.trim(),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(),
                              child: Text(uiText('Отмена')),
                            ),
                            FilledButton(
                              key: const Key('demoSaveProfile'),
                              onPressed:
                                  name.isEmpty
                                      ? null
                                      : () => Navigator.of(ctx).pop(true),
                              child: Text(uiText('Сохранить')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
          ),
    );
    if (context.mounted && save == true) {
      settings._update(name: name, about: about);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 22, 14, 6),
      child: Text(
        text,
        style: theme.textTheme.titleMedium?.copyWith(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return ListenableBuilder(
      listenable: Listenable.merge([settings, profile]),
      builder:
          (context, _) => ListView(
            key: const PageStorageKey('demoSettingsList'),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
            children: [
              ListTile(
                key: const Key('demoEditProfile'),
                leading: MaxAvatar(name: settings.name, seed: 0, radius: 24),
                title: Text(settings.name, style: theme.textTheme.titleLarge),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (settings.about.isNotEmpty)
                      Text(
                        settings.about,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    Text(
                      uiText('Редактировать профиль'),
                      style: TextStyle(color: colors.primary),
                    ),
                  ],
                ),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => _edit(context),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                child: Text(
                  uiText(
                    'Используйте вымышленные данные. Изменения сбросятся при выходе из учебного профиля.',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              heading(uiText('Сообщения')),
              SwitchListTile.adaptive(
                key: const Key('demoSendOnEnter'),
                title: Text(uiText('Отправка по вводу')),
                subtitle: Text(
                  uiText(
                    'Клавиша Enter отправляет сообщение вместо переноса строки.',
                  ),
                ),
                value: settings.sendOnEnter,
                onChanged: (value) => settings._update(sendOnEnter: value),
              ),
              SwitchListTile.adaptive(
                key: const Key('demoHidePreviews'),
                title: Text(uiText('Скрывать текст в списке чатов')),
                subtitle: Text(
                  uiText(
                    'Поиск в списке чатов будет работать только по названиям.',
                  ),
                ),
                value: settings.hidePreviews,
                onChanged: (value) => settings._update(hidePreviews: value),
              ),
              SwitchListTile.adaptive(
                key: const Key('demoHideEncrypted'),
                title: Text(uiText('Скрыть зашифрованные сообщения')),
                subtitle: const Text('Dark Message'),
                value: profile.locked,
                onChanged: profile.setLocked,
              ),
              heading(uiText('Безопасность')),
              _audience(
                'demoPhone',
                uiText('Видеть мой номер'),
                _Audience.values,
                settings._phone,
                (value) => settings._update(phone: value),
              ),
              _audience(
                'demoOnline',
                uiText('Видеть статус «в сети»'),
                const [_Audience.contacts, _Audience.nobody],
                settings._online,
                (value) => settings._update(online: value),
              ),
              _ProfilePreview(settings: settings),
              const SizedBox(height: 12),
            ],
          ),
    );
  }

  Widget _audience(
    String key,
    String title,
    List<_Audience> choices,
    _Audience selected,
    ValueChanged<_Audience> change,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title),
        Wrap(
          spacing: 6,
          children: [
            for (final choice in choices)
              ChoiceChip(
                key: ValueKey('$key-${choice.name}'),
                label: Text(choice.label),
                selected: choice == selected,
                showCheckmark: false,
                onSelected: (_) => change(choice),
              ),
          ],
        ),
      ],
    ),
  );
}

class _ProfilePreview extends StatelessWidget {
  const _ProfilePreview({required this.settings});
  final DemoSettings settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final asContact = settings._previewAsContact;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            uiText('Как видят мой профиль'),
            style: theme.textTheme.titleMedium,
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final contact in [true, false])
                ChoiceChip(
                  key: ValueKey(contact ? 'demoAsContact' : 'demoAsStranger'),
                  label: Text(
                    contact ? uiText('Контакт') : uiText('Незнакомец'),
                  ),
                  selected: contact == asContact,
                  showCheckmark: false,
                  onSelected:
                      (_) => settings._update(previewAsContact: contact),
                ),
            ],
          ),
          const Divider(),
          Text(settings.name, style: theme.textTheme.titleMedium),
          if (settings.about.isNotEmpty) Text(settings.about),
          const SizedBox(height: 8),
          Text(
            settings._phone.includes(asContact)
                ? uiText('Номер виден')
                : uiText('Номер скрыт'),
          ),
          Text(
            settings._online.includes(asContact)
                ? uiText('Статус «в сети» виден')
                : uiText('Статус «в сети» скрыт'),
          ),
        ],
      ),
    );
  }
}
