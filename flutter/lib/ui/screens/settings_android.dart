part of 'settings_screen.dart';

class _AndroidSettings extends ConsumerWidget {
  const _AndroidSettings({
    required this.owner,
    required this.mode,
    required this.pickTheme,
    required this.logout,
  });

  final int? owner;
  final ThemeMode mode;
  final VoidCallback pickTheme;
  final VoidCallback logout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final bg = dark ? const Color(0xff0f0f12) : const Color(0xfff1f3f7);
    final card = dark ? colors.surfaceContainerHighest : Colors.white;
    final id = owner;
    final confirmed = id != null && id > 0;
    final saved =
        confirmed && TickerMode.of(context)
            ? ref.watch(
              chatsListProvider.select(
                (result) =>
                    result.valueOrNull
                        ?.where(
                          (c) => c.isSaved && c.peerUserId == id && !c.isHidden,
                        )
                        .singleOrNull,
              ),
            )
            : null;
    void open(Widget page) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }

    Widget section(List<Widget> rows) => _Section(color: card, children: rows);
    Widget page(String title, List<Widget> children) => Scaffold(
      backgroundColor: bg,
      appBar: AppBar(title: Text(title), backgroundColor: bg),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
    Widget row(
      IconData icon,
      String title,
      VoidCallback action, {
      String? value,
      bool destructive = false,
    }) {
      final tint = destructive ? colors.error : colors.onSurface;
      return Semantics(
        button: true,
        child: InkWell(
          onTap: action,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
              child: Row(
                children: [
                  Icon(icon, size: 24, color: tint),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: tint,
                          ),
                        ),
                        if (value != null)
                          Text(
                            value,
                            style: TextStyle(color: colors.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  if (!destructive)
                    Icon(
                      Icons.chevron_right_rounded,
                      color: colors.onSurface.withValues(alpha: .4),
                      size: 24,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return page(uiText("Настройки"), [
      section([
        if (confirmed)
          _ProfileHeader(key: ValueKey(id), owner: id, accent: colors.primary)
        else
          const AccountCard(),
        if (confirmed) AccountPicker(currentId: id),
      ]),
      section([
        row(
          Icons.notifications_none_rounded,
          uiText("Уведомления и звук"),
          () => open(
            page(uiText("Уведомления и звук"), [
              section([const AndroidAlertsTile()]),
            ]),
          ),
        ),
        row(
          Icons.shield_outlined,
          uiText("Безопасность"),
          () => open(const SecurityScreen()),
        ),
        row(
          Icons.devices_rounded,
          uiText("Устройства"),
          () => open(const DevicesScreen()),
        ),
        row(
          Icons.chat_bubble_outline_rounded,
          uiText("Сообщения"),
          () => open(const MessageSettingsScreen()),
        ),
        if (confirmed)
          row(
            Icons.person_outline_rounded,
            uiText("Контакты"),
            () => open(const ContactsScreen()),
          ),
        if (confirmed)
          row(
            Icons.lock_outline_rounded,
            'Dark Message',
            () => open(_DarkChats(owner: id)),
          ),
        row(
          Icons.phonelink_lock_rounded,
          uiText("Блокировка MAXIM"),
          () => open(const AppLockSettingsScreen()),
        ),
      ]),
      section([
        if (saved != null)
          row(Icons.bookmark_border_rounded, uiText("Избранное"), () {
            if (ref.read(maxClientProvider).myProfileId == id) {
              open(ChatScreen(chatId: saved.id, title: uiText("Избранное")));
            }
          }),
        if (confirmed)
          row(
            Icons.archive_outlined,
            uiText("Архив"),
            () => open(const ArchivedChatsScreen()),
          ),
        if (confirmed)
          row(
            Icons.folder_open_rounded,
            uiText("Папки"),
            () => open(const FoldersScreen()),
          ),
      ]),
      section([
        row(
          Icons.palette_outlined,
          uiText("Оформление"),
          pickTheme,
          value: _themeLabels[mode],
        ),
        row(
          Icons.language_rounded,
          uiText('Язык приложения'),
          () => pickAppLanguage(context),
          value: appLanguage.label,
        ),
      ]),
      section([
        row(
          Icons.help_outline_rounded,
          uiText("Как пользоваться MAXIM"),
          () => open(const UsageGuideScreen()),
        ),
        row(
          Icons.privacy_tip_outlined,
          uiText("Политика конфиденциальности"),
          () => open(const PrivacyPolicyScreen()),
        ),
        row(
          Icons.favorite_border_rounded,
          uiText("Поддержать проект"),
          () => open(const SupportProjectScreen()),
        ),
        row(
          Icons.info_outline_rounded,
          uiText("О приложении"),
          () => open(
            page(uiText("О приложении"), [
              section(_versionRows),
              const AccountCard(),
            ]),
          ),
        ),
      ]),
      section([
        row(
          Icons.logout_rounded,
          uiText("Выйти из аккаунта"),
          logout,
          destructive: true,
        ),
      ]),
    ]);
  }
}

class _AndroidProfile extends ConsumerWidget {
  const _AndroidProfile({
    required this.owner,
    required this.name,
    required this.photo,
    required this.saving,
    required this.edit,
  });
  final int owner;
  final String? name;
  final String? photo;
  final bool saving;
  final VoidCallback? edit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final phone = maskedAccountPhone(ref.watch(maxClientProvider));
    final status = accountConnectionStatus(ref);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
      child: Row(
        children: [
          if (name == null && photo == null)
            CircleAvatar(
              radius: 34,
              backgroundColor: theme.colorScheme.primary.withValues(alpha: .12),
              child: Icon(
                Icons.person_outline_rounded,
                size: 36,
                color: theme.colorScheme.primary,
              ),
            )
          else
            MaxAvatar(
              name: name ?? uiText("Мой профиль"),
              seed: owner,
              radius: 34,
              url: photo,
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name ?? uiText("Мой профиль"),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (phone != null)
                  Text(
                    phone,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 2),
                Text(
                  status,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            MaxAction(
              icon: Icons.edit_outlined,
              tooltip: uiText("Изменить имя"),
              onPressed: edit,
            ),
        ],
      ),
    );
  }
}

// Показываем настройки конкретного чата, не открывая и не помечая переписку прочитанной.
class _DarkChats extends ConsumerStatefulWidget {
  const _DarkChats({required this.owner});
  final int owner;

  @override
  ConsumerState<_DarkChats> createState() => _DarkChatsState();
}

class _DarkChatsState extends ConsumerState<_DarkChats> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final current = ref.watch(maxClientProvider).myProfileId == widget.owner;
    final chats = ref.watch(chatsListProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Dark Message')),
      body: SafeArea(
        top: false,
        child:
            !current
                ? Center(child: Text(uiText("Профиль изменился")))
                : CustomScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const DarkResumeSettings(),
                            const SizedBox(height: 16),
                            Text(
                              uiText(
                                "Выберите чат, чтобы настроить шифрование или обменяться паролем по QR-коду.",
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              decoration: InputDecoration(
                                hintText: uiText("Поиск чата"),
                                prefixIcon: Icon(Icons.search),
                              ),
                              onChanged:
                                  (value) => setState(() => _query = value),
                            ),
                          ],
                        ),
                      ),
                    ),
                    chats.when(
                      loading:
                          () => const SliverToBoxAdapter(
                            child: Center(child: CircularProgressIndicator()),
                          ),
                      error:
                          (_, _) => SliverToBoxAdapter(
                            child: Center(
                              child: TextButton(
                                onPressed:
                                    () => ref.invalidate(chatsListProvider),
                                child: Text(uiText("Загрузить чаты ещё раз")),
                              ),
                            ),
                          ),
                      data: (items) {
                        final matches = contactNameMatcher(_query);
                        final visible =
                            items
                                .where(
                                  (chat) =>
                                      !chat.isHidden &&
                                      !chat.isArchived &&
                                      !chat.isChannel &&
                                      matches(
                                        chat.isSaved
                                            ? uiText("Избранное")
                                            : chat.title,
                                      ),
                                )
                                .toList();
                        if (visible.isEmpty) {
                          return SliverToBoxAdapter(
                            child: Center(
                              child: Text(uiText("Нет подходящих чатов")),
                            ),
                          );
                        }
                        return SliverList.builder(
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final chat = visible[index];
                            final title =
                                chat.isSaved
                                    ? uiText("Избранное")
                                    : chat.title ?? uiText("Чат");
                            return ListTile(
                              leading: MaxAvatar(
                                name: title,
                                radius: 22,
                                url: chat.avatarUrl,
                                seed: chat.id,
                                saved: chat.isSaved,
                              ),
                              title: Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _showChat(chat, title),
                            );
                          },
                        );
                      },
                    ),
                  ],
                ),
      ),
    );
  }

  void _showChat(MaxChat chat, String title) {
    FocusScope.of(context).unfocus();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder:
          (_) => Consumer(
            builder: (context, ref, _) {
              final owner = ref.watch(maxClientProvider).myProfileId;
              if (owner != widget.owner) return const SizedBox.shrink();
              final provider = darkChatProvider(chat.id);
              final dark = ref.watch(provider);
              return SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleMedium,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      DarkChatBar(
                        dark: dark,
                        chat: chat,
                        retry: () => ref.invalidate(provider),
                      ),
                      if (dark.protectionBinding case final binding?)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: DarkResumePreference(binding: binding),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
    );
  }
}
