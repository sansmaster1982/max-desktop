import 'dart:io' show File;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart' show FilePicker, FileType;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:url_launcher/url_launcher.dart' show launchUrl;

import '../../core/constants.dart';
import '../../data/max/contact_name.dart';
import '../../data/max/max_client.dart';
import '../../data/max/models/chat.dart';
import '../../data/max/models/contact.dart' show contactNameMatcher;
import '../../data/max/own_stories.dart';
import '../../data/max/profile_photo.dart';
import '../../l10n/language.dart';
import '../../state/appearance.dart';
import '../../state/chats_controller.dart';
import '../../state/connection_controller.dart';
import '../../state/message_settings.dart';
import '../../state/providers.dart';
import '../../state/session_controller.dart';
import '../../state/windows_downloads.dart';
import '../../state/windows_alerts.dart';
import '../widgets/account_card.dart';
import '../widgets/account_picker.dart';
import '../widgets/android_alerts_tile.dart';
import '../widgets/dark_chat_bar.dart';
import '../widgets/language_picker.dart';
import '../widgets/max_avatar.dart';
import '../widgets/protection_settings.dart';
import 'chat_screen.dart';
import 'chats_list_screen.dart';
import 'contacts_screen.dart';
import 'devices_screen.dart';
import 'support_project_screen.dart';
import 'folders_screen.dart';
import 'incoming_share.dart';
import 'message_settings_screen.dart';
import 'privacy_policy_screen.dart';
import 'security_screen.dart';
import 'usage_guide_screen.dart';

part 'settings_android.dart';
part 'settings_windows.dart';
part 'settings_windows_downloads.dart';
part 'settings_windows_profile.dart';
part 'settings_windows_social.dart';
part 'settings_windows_strings.dart';

const _buildNumber = String.fromEnvironment(
  'MAXIM_BUILD_NUMBER',
  defaultValue: '13080',
);

Map<ThemeMode, String> get _themeLabels => {
  ThemeMode.system: uiText("Системная"),
  ThemeMode.light: uiText("Светлая"),
  ThemeMode.dark: uiText("Тёмная"),
};

List<Widget> get _versionRows => [
  ListTile(
    leading: Icon(Icons.info_outline_rounded),
    title: Text(uiText("Версия приложения")),
    subtitle: Text(switch (defaultTargetPlatform) {
      TargetPlatform.windows =>
        '${AppMeta.name} 1.3.0 • Windows ($_buildNumber)',
      TargetPlatform.iOS => '${AppMeta.name} 1.3.0 • iOS ($_buildNumber)',
      _ => uiText("{0} 1.3.0 • Мобильная бета 3 ({1})", [
        AppMeta.name,
        _buildNumber,
      ]),
    }),
  ),
  ListTile(
    leading: Icon(Icons.cloud_outlined),
    title: Text(uiText("Версия протокола MAX")),
    subtitle: Text(
      'app ${MaxProto.appVersion}, proto v${MaxProto.protoVersion}',
    ),
  ),
];

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final background = dark ? colors.surface : const Color(0xfff1f3f7);
    final card = dark ? colors.surfaceContainerHighest : Colors.white;
    final blue = dark ? const Color(0xff79b4ff) : colors.primary;
    final mode = ref.watch(themeModeProvider);
    final owner = ref.watch(maxClientProvider).myProfileId;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _WindowsSettings(
        key: ValueKey(owner),
        owner: owner,
        logout: () => _logout(context, ref),
        selectTheme: (mode) => _setTheme(context, ref, mode),
      );
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return _AndroidSettings(
        owner: owner,
        mode: mode,
        pickTheme: () => _pickTheme(context, ref, mode, card, blue),
        logout: () => _logout(context, ref),
      );
    }
    final chevron = Icon(Icons.chevron_right_rounded, color: colors.outline);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        title: Text(uiText("Настройки")),
        backgroundColor: background,
        scrolledUnderElevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListTileTheme.merge(
                iconColor: blue,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 2,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Section(
                      color: card,
                      children: [
                        if (owner != null && owner > 0)
                          _ProfileHeader(
                            key: ValueKey(owner),
                            owner: owner,
                            accent: blue,
                          ),
                        if (owner != null && owner > 0)
                          AccountPicker(currentId: owner),
                        Theme(
                          data: theme.copyWith(
                            colorScheme: colors.copyWith(
                              surfaceContainerHighest: card,
                            ),
                            textTheme: theme.textTheme.copyWith(
                              bodyMedium: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          child: const AccountCard(),
                        ),
                      ],
                    ),
                    _Section(
                      color: card,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.palette_outlined),
                          title: Text(uiText("Оформление")),
                          subtitle: Text(_themeLabels[mode]!),
                          trailing: chevron,
                          onTap:
                              () => _pickTheme(context, ref, mode, card, blue),
                        ),
                        ListTile(
                          leading: const Icon(Icons.language_rounded),
                          title: Text(uiText('Язык приложения')),
                          subtitle: Text(appLanguage.label),
                          trailing: chevron,
                          onTap: () => pickAppLanguage(context),
                        ),
                        if (owner != null && owner > 0)
                          ListTile(
                            leading: const Icon(Icons.folder_open_rounded),
                            title: Text(uiText("Папки чатов")),
                            trailing: chevron,
                            onTap:
                                () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const FoldersScreen(),
                                  ),
                                ),
                          ),
                        ListTile(
                          leading: const Icon(Icons.shield_outlined),
                          title: Text(uiText("Безопасность")),
                          trailing: chevron,
                          onTap:
                              () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const SecurityScreen(),
                                ),
                              ),
                        ),
                        ListTile(
                          leading: const Icon(Icons.devices_rounded),
                          title: Text(uiText("Устройства")),
                          trailing: chevron,
                          onTap:
                              () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const DevicesScreen(),
                                ),
                              ),
                        ),
                        ListTile(
                          leading: const Icon(
                            Icons.chat_bubble_outline_rounded,
                          ),
                          title: Text(uiText("Сообщения")),
                          trailing: chevron,
                          onTap:
                              () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const MessageSettingsScreen(),
                                ),
                              ),
                        ),
                        if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                          ListTile(
                            leading: const Icon(Icons.lock_outline_rounded),
                            title: Text(uiText("Блокировка MAXIM")),
                            trailing: chevron,
                            onTap:
                                () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder:
                                        (_) => const AppLockSettingsScreen(),
                                  ),
                                ),
                          ),
                          if (owner != null && owner > 0)
                            ListTile(
                              leading: const Icon(Icons.shield_outlined),
                              title: const Text('Dark Message'),
                              trailing: chevron,
                              onTap:
                                  () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => _DarkChats(owner: owner),
                                    ),
                                  ),
                            ),
                        ],
                      ],
                    ),
                    _Section(
                      color: card,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.help_outline_rounded),
                          title: Text(uiText("Как пользоваться MAXIM")),
                          trailing: chevron,
                          onTap:
                              () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const UsageGuideScreen(),
                                ),
                              ),
                        ),
                        if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                          ListTile(
                            leading: const Icon(Icons.privacy_tip_outlined),
                            title: Text(uiText("Политика конфиденциальности")),
                            trailing: chevron,
                            onTap: () => PrivacyPolicyScreen.open(context),
                          ),
                          ListTile(
                            leading: const Icon(Icons.support_agent_rounded),
                            title: Text(uiText("Поддержка MAXIM")),
                            trailing: chevron,
                            onTap: () => showIosSupport(context),
                          ),
                        ] else
                          ListTile(
                            key: const ValueKey('supportProject'),
                            leading: const Icon(Icons.favorite_border_rounded),
                            title: Text(uiText("Поддержать проект")),
                            trailing: chevron,
                            onTap:
                                () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder:
                                        (_) => const SupportProjectScreen(),
                                  ),
                                ),
                          ),
                        ListTile(
                          leading: const Icon(Icons.logout_rounded),
                          title: Text(uiText("Выйти из аккаунта")),
                          iconColor: colors.error,
                          textColor: colors.error,
                          onTap: () => _logout(context, ref),
                        ),
                      ],
                    ),
                    _Section(color: card, children: _versionRows),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickTheme(
    BuildContext context,
    WidgetRef ref,
    ThemeMode current,
    Color card,
    Color blue,
  ) async {
    final selected = await showModalBottomSheet<ThemeMode>(
      context: context,
      showDragHandle: true,
      backgroundColor: card,
      isScrollControlled: true,
      useSafeArea: true,
      builder:
          (ctx) => SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    uiText("Оформление"),
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  for (final entry in _themeLabels.entries)
                    ListTile(
                      leading: Icon(switch (entry.key) {
                        ThemeMode.system => Icons.brightness_auto_outlined,
                        ThemeMode.light => Icons.light_mode_outlined,
                        ThemeMode.dark => Icons.dark_mode_outlined,
                      }, color: blue),
                      title: Text(entry.value),
                      selected: entry.key == current,
                      selectedColor: blue,
                      trailing:
                          entry.key == current
                              ? Icon(Icons.check_rounded, color: blue)
                              : null,
                      onTap: () => Navigator.of(ctx).pop(entry.key),
                    ),
                ],
              ),
            ),
          ),
    );
    if (selected == null || !context.mounted) return;
    await _setTheme(context, ref, selected);
  }

  Future<void> _setTheme(
    BuildContext context,
    WidgetRef ref,
    ThemeMode selected,
  ) async {
    final saved = await ref.read(themeModeProvider.notifier).setMode(selected);
    if (!saved && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uiText("Не удалось сохранить тему. Она действует до перезапуска."),
          ),
        ),
      );
    }
  }

  Future<void> _logout(BuildContext context, WidgetRef ref) async {
    final multiple =
        (ref.read(savedAccountsProvider).valueOrNull?.length ?? 0) > 1;
    final owner = ref.read(maxClientProvider).myProfileId;
    var keep = false;
    // null cancels the dialog. Both true and false mean confirmed sign-out.
    final choice = await showDialog<bool>(
      context: context,
      builder:
          (context) => StatefulBuilder(
            builder:
                (ctx, update) => AlertDialog(
                  scrollable: true,
                  title: Text(uiText("Выйти из аккаунта?")),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (owner != null && owner > 0)
                        CheckboxListTile(
                          key: const ValueKey('keepDarkPasswordsOnLogout'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            uiText(
                              "Оставить пароли Dark Message на этом устройстве",
                            ),
                          ),
                          value: keep,
                          onChanged:
                              (value) => update(() => keep = value == true),
                        ),
                      Text(
                        keep
                            ? uiText(
                              "После входа в этот же аккаунт запомненные пароли снова будут доступны. Это не резервная копия для переустановки.",
                            )
                            : uiText(
                              "Сохранённые пароли чатов Dark Message этого аккаунта будут удалены. Для чтения переписки понадобится ввести их снова или перенести по QR-коду.",
                            ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        uiText(
                          "Локальная история и контакты останутся на устройстве. Вы увидите их при следующем входе в этот аккаунт.",
                        ),
                      ),
                      if (multiple)
                        Text(
                          uiText("Остальные профили останутся на устройстве."),
                        ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(uiText("Отмена")),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(keep),
                      child: Text(uiText("Выйти")),
                    ),
                  ],
                ),
          ),
    );
    if (choice == null ||
        !context.mounted ||
        ref.read(maxClientProvider).myProfileId != owner) {
      return;
    }
    await ref
        .read(sessionProvider.notifier)
        .logout(keepDarkPasswordsFor: choice ? owner : null);
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.color, required this.children});

  final Color color;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final android = defaultTargetPlatform == TargetPlatform.android;
    return Padding(
      padding: EdgeInsets.only(bottom: android ? 20 : 14),
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(android ? 26 : 20),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (android) const SizedBox(height: 4),
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: android ? .5 : 1,
                  thickness: .5,
                  indent: android ? 64 : 56,
                  endIndent: android ? 16 : 0,
                  color:
                      android
                          ? Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: .08)
                          : null,
                ),
              children[i],
            ],
            if (android) const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}

// Используем только контакт владельца. В ответе также могут быть другие контакты.
typedef _OwnerProfile =
    ({
      String? name,
      String? photo,
      String? firstName,
      String? lastName,
      String description,
    });

_OwnerProfile? _ownerProfile(Map data, int owner) {
  final profile = data['profile'] is Map ? data['profile'] as Map : data;
  final contact =
      profile['contact'] is Map ? profile['contact'] as Map : profile;
  final id = contact['id'];
  if (id != owner && id != owner.toString()) return null;
  final display = displayContactName(
    contact.map((key, value) => MapEntry(key.toString(), value)),
  );
  // Prefer ONEME over address-book aliases. Never guess name parts on spaces.
  final names = contact['names'];
  final records = names is List ? names.whereType<Map>() : const <Map>[];
  final canonical =
      <Map>[
            contact,
            ...records.where((item) => item['type'] == 'ONEME'),
            ...records.where((item) => !item.containsKey('type')),
          ]
          .where(
            (item) => item['firstName'] is String || item['lastName'] is String,
          )
          .firstOrNull;
  String? part(String key) {
    final value = canonical?[key];
    return value is String ? value.trim() : null;
  }

  final first = part('firstName');
  final last = part('lastName');
  final full = [
    first,
    last,
  ].whereType<String>().where((s) => s.isNotEmpty).join(' ');
  final name =
      defaultTargetPlatform == TargetPlatform.windows && full.isNotEmpty
          ? full
          : display;
  final safe = name != null && !RegExp(r'^[+()\s\d-]{7,}$').hasMatch(name);
  return (
    name: safe ? name : null,
    firstName: safe ? first : null,
    lastName: safe ? last : null,
    description:
        contact['description'] is String
            ? contact['description'] as String
            : '',
    photo: displayAvatarUrl(contact),
  );
}

final _profileProvider = FutureProvider.autoDispose.family<_OwnerProfile?, int>(
  (ref, owner) async {
    final client = ref.watch(maxClientProvider);
    if (client.myProfileId != owner) return null;
    final data = await client.currentProfile();
    return client.myProfileId == owner ? _ownerProfile(data, owner) : null;
  },
);

Future<String?> _saveProfileName(
  BuildContext context,
  WidgetRef ref,
  int owner,
  String input, {
  String? lastName,
}) async {
  final client = ref.read(maxClientProvider);
  if (client.myProfileId != owner) return null;
  final result = await client.updateProfileName(input, lastName: lastName);
  if (!context.mounted || client.myProfileId != owner) return null;
  final name =
      _ownerProfile(result, owner)?.name ??
      [input, if (lastName != null && lastName.isNotEmpty) lastName].join(' ');
  await _rememberAccountLabel(context, ref, owner, name);
  return name;
}

Future<void> _rememberAccountLabel(
  BuildContext context,
  WidgetRef ref,
  int owner,
  String name,
) async {
  try {
    await ref.read(secureStorageProvider).renameActiveAccount(owner, name);
    if (context.mounted) ref.invalidate(savedAccountsProvider);
  } catch (_) {
    // A stale local label must not prompt another server update.
  }
}

class _ProfileHeader extends ConsumerStatefulWidget {
  const _ProfileHeader({super.key, required this.owner, required this.accent});

  final int owner;
  final Color accent;

  @override
  ConsumerState<_ProfileHeader> createState() => _ProfileHeaderState();
}

class _ProfileHeaderState extends ConsumerState<_ProfileHeader> {
  bool _saving = false;
  String? _editedName;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final online =
        ref.watch(connectionStateProvider).valueOrNull ==
        MaxConnectionState.connected;
    // IndexedStack также строит скрытые вкладки. Читаем профиль только при открытии.
    final profile =
        online && TickerMode.of(context)
            ? ref.watch(_profileProvider(widget.owner)).valueOrNull
            : null;
    final name = _editedName ?? profile?.name;
    if (defaultTargetPlatform == TargetPlatform.android) {
      return _AndroidProfile(
        owner: widget.owner,
        name: name,
        photo: profile?.photo,
        saving: _saving,
        edit: !online || _saving ? null : () => _editName(name),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
      child: Row(
        children: [
          if (name == null)
            CircleAvatar(
              radius: 31,
              backgroundColor: widget.accent.withValues(alpha: .12),
              foregroundColor: widget.accent,
              child: const Icon(Icons.person_outline_rounded, size: 34),
            )
          else
            MaxAvatar(name: name, radius: 31, seed: widget.owner),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name ?? uiText("Мой профиль"),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: widget.accent,
                    padding: EdgeInsets.zero,
                    alignment: Alignment.centerLeft,
                    minimumSize: const Size(0, 36),
                  ),
                  onPressed: !online || _saving ? null : () => _editName(name),
                  icon:
                      _saving
                          ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                          : const Icon(Icons.edit_outlined, size: 17),
                  label: Text(uiText("Изменить имя")),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editName(String? current) async {
    final client = ref.read(maxClientProvider);
    final owner = widget.owner;
    var name = current ?? '';
    final input = await showDialog<String>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, refresh) {
              final valid = name.trim().isNotEmpty && name.trim() != current;
              return AlertDialog(
                title: Text(uiText("Изменить имя")),
                scrollable: true,
                content: TextFormField(
                  initialValue: current,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(labelText: uiText("Имя")),
                  onChanged: (value) => refresh(() => name = value),
                  onFieldSubmitted: (value) {
                    if (valid) Navigator.of(ctx).pop(value.trim());
                  },
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(uiText("Отмена")),
                  ),
                  FilledButton(
                    onPressed:
                        valid ? () => Navigator.of(ctx).pop(name.trim()) : null,
                    child: Text(uiText("Сохранить")),
                  ),
                ],
              );
            },
          ),
    );
    if (!mounted || input == null || client.myProfileId != owner) return;
    setState(() => _saving = true);
    try {
      final updated = await _saveProfileName(context, ref, owner, input);
      if (!mounted || client.myProfileId != owner) return;
      _editedName = updated;
    } catch (_) {
      if (!mounted || client.myProfileId != owner) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(uiText("Не удалось изменить имя. Попробуйте ещё раз.")),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
