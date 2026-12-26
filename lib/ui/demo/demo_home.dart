import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../widgets/max_avatar.dart';
import 'demo_call.dart';
import 'demo_chat.dart';
import 'demo_profile.dart';
import 'demo_settings.dart';

enum _View { chats, unread, contacts }

/// One visit owns the entire sample. Leaving this route discards the profile
/// and the local appearance choice without affecting any signed-in user.
class DemoHome extends StatefulWidget {
  const DemoHome({super.key});

  @override
  State<DemoHome> createState() => _DemoHomeState();
}

class _DemoHomeState extends State<DemoHome> {
  final _profile = DemoProfile();
  final _settings = DemoSettings();
  final _search = TextEditingController();
  _View _view = _View.chats;
  ThemeData? _theme;

  @override
  void dispose() {
    _search.dispose();
    _settings.dispose();
    _profile.dispose();
    super.dispose();
  }

  void _select(_View view) {
    if (_view == view) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _view = view;
      _search.clear();
    });
  }

  List<DemoChat> get _visible {
    final query = _search.text.trim().toLowerCase();
    final contacts = _view == _View.contacts;
    final chats =
        _profile.chats.where((chat) {
          if (contacts && chat.group) return false;
          if (_view == _View.unread && chat.unread == 0) return false;
          return query.isEmpty ||
              chat.title.toLowerCase().contains(query) ||
              (!contacts &&
                  !_settings.hidePreviews &&
                  !chat.protected &&
                  chat.preview.toLowerCase().contains(query));
        }).toList();
    if (contacts) {
      chats.sort((a, b) => a.title.compareTo(b.title));
    }
    return chats;
  }

  void _open(DemoChat chat) {
    _profile.markRead(chat);
    _push(
      DemoChatScreen(
        profile: _profile,
        chat: chat,
        sendOnEnter: _settings.sendOnEnter,
      ),
    );
  }

  void _push(Widget page) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    final theme = _theme ?? Theme.of(context);
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => Theme(data: theme, child: page)),
    );
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = _theme ?? Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    return Theme(
      data: theme,
      child: Scaffold(
        key: const Key('demoHome'),
        backgroundColor: colors.surfaceContainerHighest,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Text(uiText('Учебный профиль')),
          actions: [
            IconButton(
              key: const Key('demoTheme'),
              tooltip: dark ? uiText('Светлая') : uiText('Тёмная'),
              onPressed:
                  () => setState(() {
                    _theme = dark ? AppTheme.light() : AppTheme.dark();
                  }),
              icon: Icon(
                dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              ),
            ),
            IconButton(
              key: const Key('demoExit'),
              tooltip: uiText('Выйти из учебного профиля'),
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Material(
              color: colors.surface,
              child: SafeArea(
                top: false,
                child: ListenableBuilder(
                  listenable: Listenable.merge([_profile, _settings]),
                  builder: (context, _) => _inbox(context),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _inbox(BuildContext context) {
    final chats = _visible;
    final colors = Theme.of(context).colorScheme;
    final contacts = _view == _View.contacts;
    final allRead = _view == _View.unread && _search.text.trim().isEmpty;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        Container(
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: .09),
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(Icons.school_outlined, color: colors.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  uiText(
                    'Чаты вымышлены. Сообщения остаются на устройстве и удаляются при выходе.',
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('demoSearch'),
          controller: _search,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText:
                contacts ? uiText('Поиск по имени') : uiText('Поиск чатов'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon:
                _search.text.isEmpty
                    ? null
                    : IconButton(
                      tooltip: uiText('Очистить поиск'),
                      onPressed: () => setState(_search.clear),
                      icon: const Icon(Icons.close_rounded),
                    ),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final (view, key, label) in [
              (_View.chats, 'demoChats', uiText('Чаты')),
              (_View.unread, 'demoUnread', uiText('Непрочитанные')),
              (_View.contacts, 'demoContacts', uiText('Контакты')),
            ])
              ChoiceChip(
                key: ValueKey(key),
                label: Text(label),
                showCheckmark: false,
                selected: _view == view,
                onSelected: (_) => _select(view),
              ),
            if (defaultTargetPlatform == TargetPlatform.android)
              ActionChip(
                key: const Key('demoCall'),
                avatar: const Icon(Icons.phone_outlined),
                label: Text(uiText('Проверка звонка')),
                onPressed: () => _push(const DemoCallScreen()),
              ),
            ActionChip(
              key: const Key('demoSettings'),
              avatar: const Icon(Icons.settings_outlined),
              label: Text(uiText('Настройки')),
              onPressed:
                  () => _push(
                    Scaffold(
                      appBar: AppBar(title: Text(uiText('Настройки'))),
                      body: SafeArea(
                        top: false,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: DemoSettingsPanel(
                              settings: _settings,
                              profile: _profile,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
            ),
          ],
        ),
        if (chats.isEmpty) ...[
          const SizedBox(height: 40),
          Text(
            allRead
                ? uiText('Нет непрочитанных чатов')
                : uiText('Ничего не найдено'),
            textAlign: TextAlign.center,
          ),
          if (allRead)
            TextButton(
              onPressed: () => _select(_View.chats),
              child: Text(uiText('Все чаты')),
            ),
        ],
        for (final chat in chats) ...[
          ListTile(
            key: ValueKey('demoChat-${chat.id}'),
            contentPadding: const EdgeInsets.symmetric(vertical: 5),
            leading: MaxAvatar(name: chat.title, seed: chat.id, radius: 24),
            title: Row(
              children: [
                if (chat.group) ...[
                  Icon(
                    Icons.group_rounded,
                    size: 18,
                    semanticLabel: uiText('Группа'),
                  ),
                  const SizedBox(width: 5),
                ],
                Expanded(
                  child: Text(
                    chat.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (!contacts)
                  Text(
                    MaterialLocalizations.of(context).formatTimeOfDay(
                      TimeOfDay.fromDateTime(chat.time),
                      alwaysUse24HourFormat: true,
                    ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            subtitle:
                contacts
                    ? null
                    : Row(
                      children: [
                        Expanded(
                          child: Text(
                            _settings.hidePreviews
                                ? uiText('Текст сообщения скрыт')
                                : chat.preview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (chat.unread > 0) ...[
                          const SizedBox(width: 8),
                          Badge.count(
                            count: chat.unread,
                            backgroundColor: colors.primary,
                          ),
                        ],
                      ],
                    ),
            onTap: () => _open(chat),
          ),
          const Divider(indent: 64, height: 1),
        ],
      ],
    );
  }
}
