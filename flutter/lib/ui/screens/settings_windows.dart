part of 'settings_screen.dart';

enum _SettingsPage {
  profile('Редактировать профиль', Icons.person_outline),
  invite('Пригласить друзей', Icons.link_rounded),
  notifications('Уведомления', Icons.notifications_none_rounded, divider: true),
  security('Безопасность', Icons.lock_outline_rounded),
  appLock('Блокировка MAXIM', Icons.phonelink_lock_rounded),
  devices('Устройства', Icons.devices_rounded),
  messages('Сообщения', Icons.chat_bubble_outline_rounded),
  dark('Dark Message', Icons.shield_outlined),
  stories('Мои истории', Icons.history_rounded, divider: true),
  folders('Папки', Icons.folder_open_rounded),
  appearance('Оформление', Icons.palette_outlined, divider: true),
  storage('Данные и память', Icons.storage_rounded),
  language('Язык приложения', Icons.language_rounded),
  keyboard('Сочетания клавиш', Icons.keyboard_outlined, divider: true),
  accounts('Профили', Icons.person_add_alt_1_outlined, divider: true),
  business('MAX для бизнеса', Icons.business_center_outlined, divider: true),
  help('Помощь', Icons.help_outline_rounded),
  support('Поддержать проект', Icons.favorite_border_rounded),
  about('О приложении', Icons.info_outline_rounded);

  const _SettingsPage(this.label, this.icon, {this.divider = false});
  final String label;
  final IconData icon;
  final bool divider;
  String get title => _windowsLabel(label);
}

class _WindowsSettings extends ConsumerStatefulWidget {
  const _WindowsSettings({
    super.key,
    required this.owner,
    required this.logout,
    required this.selectTheme,
  });

  final int? owner;
  final VoidCallback logout;
  final ValueChanged<ThemeMode> selectTheme;

  @override
  ConsumerState<_WindowsSettings> createState() => _WindowsSettingsState();
}

class _WindowsSettingsState extends ConsumerState<_WindowsSettings> {
  _SettingsPage _selected = _SettingsPage.profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final id = widget.owner;
    final confirmed = id != null && id > 0;
    final online =
        ref.watch(connectionStateProvider).valueOrNull ==
        MaxConnectionState.connected;
    final profile =
        confirmed && online && TickerMode.of(context)
            ? ref.watch(_profileProvider(id)).valueOrNull
            : null;
    final name = profile?.name ?? uiText('Мой профиль');
    final phone = maskedAccountPhone(ref.watch(maxClientProvider));
    final status = accountConnectionStatus(ref);
    final divider = Divider(
      height: 15,
      thickness: 1,
      indent: 16,
      endIndent: 16,
      color: colors.outlineVariant,
    );
    Widget detail(_SettingsPage page) => _SettingsDetail(
      key: ValueKey(page),
      page: page,
      owner: id,
      logout: widget.logout,
      selectTheme: widget.selectTheme,
    );

    return LayoutBuilder(
      builder: (context, bounds) {
        final split = bounds.maxWidth >= 640;
        Widget row(_SettingsPage page) {
          final selected = split && page == _selected;
          final invite = page == _SettingsPage.invite;
          final header = page == _SettingsPage.profile;
          final accent =
              invite
                  ? (dark ? const Color(0xffb39aff) : const Color(0xff7044dd))
                  : null;
          return ListTile(
            key: ValueKey('settings-${page.name}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            minTileHeight: header ? 76 : 46,
            minLeadingWidth: 22,
            horizontalTitleGap: 12,
            leading:
                header
                    ? MaxAvatar(
                      name: name,
                      seed: id,
                      radius: 25,
                      url: profile?.photo,
                    )
                    : Icon(
                      page.icon,
                      size: 22,
                      color: accent ?? colors.onSurfaceVariant,
                    ),
            title: Text(
              header ? name : page.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: accent ?? colors.onSurface,
              ),
            ),
            subtitle: header ? Text(phone ?? status) : null,
            trailing:
                invite
                    ? null
                    : Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
            selected: selected,
            selectedTileColor:
                dark ? const Color(0xff23354a) : const Color(0xffeaf4ff),
            onTap: () {
              if (split) {
                if (!selected) setState(() => _selected = page);
              } else {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => detail(page)));
              }
            },
          );
        }

        final menu = Material(
          color: colors.surface,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 12),
                child: Text(
                  uiText('Настройки'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              row(_SettingsPage.profile),
              divider,
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    children: [
                      for (final page in _SettingsPage.values.skip(1)) ...[
                        if (page.divider) divider,
                        row(page),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
        if (!split) return menu;
        return Row(
          children: [
            SizedBox(
              width: (bounds.maxWidth * .31).clamp(252.0, 360.0),
              child: menu,
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: colors.outlineVariant,
            ),
            Expanded(child: detail(_selected)),
          ],
        );
      },
    );
  }
}

class _SettingsDetail extends ConsumerWidget {
  const _SettingsDetail({
    super.key,
    required this.page,
    required this.owner,
    required this.logout,
    required this.selectTheme,
  });

  final _SettingsPage page;
  final int? owner;
  final VoidCallback logout;
  final ValueChanged<ThemeMode> selectTheme;

  Future<void> _openHelp(BuildContext context) async {
    final help = Uri.https('help.max.ru', '/');
    try {
      if (await launchUrl(help)) return;
    } catch (_) {
      // Keep a copyable link if Windows has no browser assigned.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: SelectableText(help.toString())));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final id = owner;
    final confirmed = id != null && id > 0;
    final body = switch (page) {
      _SettingsPage.security => const SecurityScreen(),
      _SettingsPage.appLock => const AppLockSettingsScreen(),
      _SettingsPage.support => const SupportProjectScreen(),
      _SettingsPage.devices => const DevicesScreen(),
      _SettingsPage.folders => const FoldersScreen(),
      _SettingsPage.messages => const MessageSettingsScreen(),
      _SettingsPage.dark when confirmed => _DarkChats(owner: id),
      _SettingsPage.help => Column(
        children: [
          const Expanded(child: UsageGuideScreen()),
          Material(
            color: colors.surface,
            child: ListTile(
              leading: const Icon(Icons.help_outline_rounded),
              title: Text(_windowsLabel('Открыть справку MAX')),
              subtitle: const Text('help.max.ru'),
              trailing: const Icon(Icons.open_in_new_rounded),
              onTap: () => _openHelp(context),
            ),
          ),
        ],
      ),
      _ => Scaffold(
        appBar: AppBar(title: Text(page.title)),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 688),
            child: switch (page) {
              _SettingsPage.notifications when confirmed => _ChatAlerts(
                owner: id,
              ),
              _SettingsPage.stories when confirmed => _OwnStories(owner: id),
              _ => SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _content(context, ref),
                ),
              ),
            },
          ),
        ),
      ),
    };
    return Theme(
      data: theme.copyWith(
        scaffoldBackgroundColor:
            colors.brightness == Brightness.dark
                ? const Color(0xff1b202a)
                : const Color(0xffedeef2),
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: colors.surface,
          toolbarHeight: 56,
          centerTitle: true,
          titleTextStyle: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: colors.onSurface,
          ),
        ),
        listTileTheme: theme.listTileTheme.copyWith(
          minTileHeight: 50,
          minLeadingWidth: 22,
        ),
      ),
      child: body,
    );
  }

  List<Widget> _content(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final id = owner;
    final confirmed = id != null && id > 0;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    Widget card(List<Widget> rows) => Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, row) in rows.indexed) ...[
            if (index != 0) const Divider(height: 1, indent: 16, endIndent: 16),
            row,
          ],
        ],
      ),
    );
    Widget choice(
      String title,
      bool selected,
      VoidCallback select, {
      IconData? icon,
    }) => ListTile(
      leading: icon == null ? null : Icon(icon),
      title: Text(title),
      selected: selected,
      trailing: selected ? const Icon(Icons.check_circle) : null,
      onTap: select,
    );
    switch (page) {
      case _SettingsPage.profile:
      case _SettingsPage.accounts:
        return [
          if (page == _SettingsPage.accounts)
            card([AccountPicker(currentId: id, inSheet: true)])
          else if (confirmed)
            _WindowsProfile(owner: id)
          else
            Text(uiText('Профиль не подтверждён')),
          const SizedBox(height: 18),
          card([
            ListTile(
              leading: const Icon(Icons.logout_rounded),
              title: Text(uiText('Выйти из аккаунта')),
              iconColor: colors.error,
              textColor: colors.error,
              onTap: logout,
            ),
          ]),
        ];
      case _SettingsPage.appearance:
        final mode = ref.watch(themeModeProvider);
        return [
          card([
            for (final entry in _themeLabels.entries)
              choice(
                entry.value,
                mode == entry.key,
                () => selectTheme(entry.key),
                icon: switch (entry.key) {
                  ThemeMode.system => Icons.brightness_auto_outlined,
                  ThemeMode.light => Icons.light_mode_outlined,
                  ThemeMode.dark => Icons.dark_mode_outlined,
                },
              ),
          ]),
        ];
      case _SettingsPage.language:
        Future<void> select(String? code) async {
          if (!await appLanguage.select(code) && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(uiText('Не удалось сохранить язык.'))),
            );
          }
        }
        return [
          ValueListenableBuilder<String?>(
            valueListenable: appLanguage,
            builder:
                (context, value, _) => card([
                  choice(
                    uiText('Как на устройстве'),
                    value == null,
                    () => select(null),
                  ),
                  for (final language in languageNames.entries)
                    choice(
                      language.value,
                      value == language.key,
                      () => select(language.key),
                    ),
                ]),
          ),
        ];
      case _SettingsPage.keyboard:
        final enter = ref.watch(sendOnEnterProvider);
        Future<void> sendWith(bool value) async {
          final saved = await ref
              .read(sendOnEnterProvider.notifier)
              .setEnabled(value);
          if (!saved && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  uiText(
                    'Не удалось сохранить настройку. Она действует до перезапуска.',
                  ),
                ),
              ),
            );
          }
        }
        return [
          Text(_windowsLabel('ОТПРАВЛЯТЬ СООБЩЕНИЕ В ЧАТЕ'), style: caption),
          const SizedBox(height: 8),
          card([
            choice(
              _windowsLabel('Нажав на Enter'),
              enter,
              () => sendWith(true),
            ),
            choice(
              _windowsLabel('Нажав на Ctrl + Enter'),
              !enter,
              () => sendWith(false),
            ),
          ]),
          const SizedBox(height: 8),
          Text(_windowsLabel('Shift + Enter — новая строка.'), style: caption),
          const SizedBox(height: 20),
          card([
            for (final (label, keys) in const [
              ('Чаты', 'Ctrl+1'),
              ('Контакты', 'Ctrl+2'),
              ('Звонки', 'Ctrl+3'),
              ('Настройки', 'Ctrl+,'),
              ('Поиск чатов', 'Ctrl+K'),
              ('Поиск в открытом чате', 'Ctrl+F'),
              ('Ответить на последнее сообщение', 'Ctrl+R'),
              ('Назад', 'Esc'),
            ])
              ListTile(
                title: Text(_windowsLabel(label)),
                trailing: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 3,
                      horizontal: 8,
                    ),
                    child: Text(
                      keys,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
          ]),
        ];
      case _SettingsPage.storage:
        return [
          card([const _WindowsDownloads()]),
          const SizedBox(height: 16),
          const AccountCard(),
        ];
      case _SettingsPage.about:
        return [
          card(_versionRows),
          const SizedBox(height: 12),
          Text(_windowsLabel('Неофициальный клиент MAX.'), style: caption),
        ];
      case _SettingsPage.invite:
        return [
          card([_InviteFriends(owner: id)]),
        ];
      case _SettingsPage.business:
        return [
          card([
            ListTile(
              leading: Icon(page.icon),
              title: Text(
                _windowsLabel(
                  'Откройте этот раздел в официальном приложении MAX. В этой сборке он пока недоступен.',
                ),
              ),
            ),
          ]),
        ];
      default:
        return [Text(uiText('Профиль не подтверждён'))];
    }
  }
}

// Banner settings are local to this profile. Per-chat mutes remain shared
// with the chat list.
class _ChatAlerts extends ConsumerStatefulWidget {
  const _ChatAlerts({required this.owner});

  final int owner;

  @override
  ConsumerState<_ChatAlerts> createState() => _ChatAlertsState();
}

class _ChatAlertsState extends ConsumerState<_ChatAlerts> {
  int? _saving;
  bool _savingAlert = false;
  String _query = '';

  Future<void> _saveAlert(Future<bool> Function() commit) async {
    if (_savingAlert ||
        ref.read(maxClientProvider).myProfileId != widget.owner) {
      return;
    }
    setState(() => _savingAlert = true);
    final saved = await commit();
    if (!mounted) return;
    setState(() => _savingAlert = false);
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_windowsLabel('Не удалось сохранить настройку.')),
        ),
      );
    }
  }

  Future<void> _toggle(int id, bool enabled) async {
    if (_saving != null ||
        ref.read(maxClientProvider).myProfileId != widget.owner) {
      return;
    }
    setState(() => _saving = id);
    try {
      await ref.read(chatsListProvider.notifier).toggleMute(id, !enabled);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_windowsLabel('Не удалось сохранить настройку.')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final taskbar = ref.watch(windowsAlertsProvider);
    final provider = windowsNotificationsProvider(widget.owner);
    final options = ref.watch(provider);
    void save(WindowsNotifications next) {
      _saveAlert(() => ref.read(provider.notifier).save(next));
    }

    return ref
        .watch(chatsListProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error:
              (_, _) => Center(
                child: TextButton(
                  onPressed: () => ref.invalidate(chatsListProvider),
                  child: Text(uiText('Загрузить чаты ещё раз')),
                ),
              ),
          data: (items) {
            final matches = contactNameMatcher(_query);
            final chats =
                items
                    .where(
                      (c) =>
                          !c.isHidden &&
                          !c.isArchived &&
                          !c.isSaved &&
                          matches(c.title),
                    )
                    .toList();
            return ListView.builder(
              padding: const EdgeInsets.all(24),
              itemCount: 1 + (chats.isEmpty ? 1 : chats.length),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Material(
                        color: colors.surface,
                        child: Column(
                          children: [
                            SwitchListTile(
                              key: const ValueKey('windowsBanner'),
                              value: options.banner,
                              onChanged:
                                  _savingAlert
                                      ? null
                                      : (v) =>
                                          save(options.copyWith(banner: v)),
                              secondary: const Icon(
                                Icons.notifications_outlined,
                              ),
                              title: Text(_windowsLabel('Уведомления Windows')),
                              subtitle: Text(
                                _windowsLabel(
                                  'Для этого профиля, пока MAXIM работает в фоне.',
                                ),
                              ),
                            ),
                            SwitchListTile(
                              key: const ValueKey('windowsPreview'),
                              value: options.showText,
                              onChanged:
                                  _savingAlert || !options.banner
                                      ? null
                                      : (v) =>
                                          save(options.copyWith(preview: v)),
                              secondary: const Icon(Icons.subject_rounded),
                              title: Text(
                                _windowsLabel('Показывать текст сообщений'),
                              ),
                              subtitle: Text(
                                _windowsLabel(
                                  'В защищённых чатах текст всегда скрыт.',
                                ),
                              ),
                            ),
                            SwitchListTile(
                              key: const ValueKey('windowsSound'),
                              value: options.sound,
                              onChanged:
                                  _savingAlert
                                      ? null
                                      : (v) => save(options.copyWith(sound: v)),
                              secondary: const Icon(Icons.volume_up_outlined),
                              title: Text(uiText('Звук уведомлений')),
                            ),
                            SwitchListTile(
                              value: taskbar,
                              onChanged:
                                  _savingAlert
                                      ? null
                                      : (v) => _saveAlert(
                                        () => ref
                                            .read(
                                              windowsAlertsProvider.notifier,
                                            )
                                            .setEnabled(v),
                                      ),
                              secondary: const Icon(
                                Icons.desktop_windows_outlined,
                              ),
                              title: Text(
                                _windowsLabel('Мигание значка в панели задач'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search_rounded),
                          hintText: uiText('Поиск чата'),
                          fillColor: colors.surface,
                        ),
                        onChanged: (value) => setState(() => _query = value),
                      ),
                      const SizedBox(height: 12),
                    ],
                  );
                }
                if (chats.isEmpty) return Text(uiText('Нет подходящих чатов'));
                final chat = chats[index - 1];
                return Material(
                  color: colors.surface,
                  child: SwitchListTile(
                    value: !chat.isMuted,
                    onChanged:
                        _saving != null
                            ? null
                            : (enabled) => _toggle(chat.id, enabled),
                    title: Text(
                      chat.title ?? uiText('Чат'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    secondary: Icon(
                      chat.isMuted
                          ? Icons.notifications_off_outlined
                          : Icons.notifications_none_rounded,
                    ),
                  ),
                );
              },
            );
          },
        );
  }
}
