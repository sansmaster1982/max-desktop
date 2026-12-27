import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/strings.dart';
import '../../state/chat_folders.dart';
import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import '../widgets/account_picker.dart';
import 'calls_list_screen.dart';
import 'chat_screen.dart';
import 'chats_list_screen.dart';
import 'contacts_screen.dart';
import 'desktop_pane.dart';
import 'settings_screen.dart';

enum _Section { chats, contacts, calls, settings }

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  var _section = _Section.chats;
  String _filter = 'all';
  int? _chat;
  GlobalKey<ChatScreenState> _chatKey = GlobalKey<ChatScreenState>();
  String? _title;
  int _searchRequest = 0;
  double _listWidth = 348;
  final _keyboard = FocusNode();

  @override
  void dispose() {
    _keyboard.dispose();
    super.dispose();
  }

  void _show(_Section section, [String filter = 'all']) {
    _keyboard.requestFocus();
    setState(() {
      _section = section;
      if (section == _Section.chats) _filter = filter;
    });
  }

  void _selectChat(int id, String? title) {
    if (_chat == id) {
      _chatKey.currentState?.checkLatestMessage();
      return;
    }
    _keyboard.requestFocus();
    setState(() {
      _chat = id;
      _chatKey = GlobalKey<ChatScreenState>();
      _title = title;
    });
  }

  void _search() {
    _show(_Section.chats);
    setState(() => _searchRequest++);
  }

  void _escape() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      _keyboard.requestFocus();
    } else if (_section != _Section.chats) {
      _show(_Section.chats);
    } else {
      setState(() {
        _chat = null;
        _title = null;
      });
    }
  }

  void _accounts() {
    final id = ref.read(maxClientProvider).myProfileId;
    if (id != null && id > 0) showAccountPicker(context, currentId: id);
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final colors = Theme.of(context).colorScheme;
    final chats = ref.watch(chatsListProvider).valueOrNull;
    final folders = ref
        .watch(chatFoldersProvider)
        .where((f) => !f.hideIfEmpty || chats == null || chats.any(f.contains));
    final active =
        _filter.startsWith('folder/') &&
                !folders.any((f) => 'folder/${f.id}' == _filter)
            ? 'all'
            : _filter;
    final unread =
        chats
            ?.where((c) => !c.isHidden && !c.isArchived && c.unreadCount > 0)
            .toList();
    final muted = colors.onSurfaceVariant;
    Widget tab(
      _Section section,
      String label,
      IconData icon, {
      String filter = 'all',
      int? count,
      String? shortcut,
      Key? key,
    }) {
      final selected =
          _section == section &&
          (section != _Section.chats || filter == active);
      final fg = selected ? colors.primary : muted;
      return Semantics(
        selected: selected,
        button: true,
        child: Tooltip(
          message: shortcut == null ? label : '$label  ·  $shortcut',
          child: InkWell(
            key: key,
            onTap: () => _show(section, filter),
            onSecondaryTap: section == _Section.settings ? _accounts : null,
            onLongPress: section == _Section.settings ? _accounts : null,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
              decoration: BoxDecoration(
                color: selected ? colors.primary.withValues(alpha: .09) : null,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Badge.count(
                    isLabelVisible: (count ?? 0) > 0,
                    count: count ?? 0,
                    backgroundColor: selected ? colors.primary : muted,
                    child: Icon(icon, color: fg, size: 23),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: fg,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final rail = SizedBox(
      width: 84,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 8, 5, 6),
        child: Column(
          children: [
            Expanded(
              child: ListView(
                primary: false,
                children: [
                  tab(
                    _Section.chats,
                    uiText('Все'),
                    Icons.chat_bubble_rounded,
                    key: const ValueKey('desktopAll'),
                    count: unread?.length,
                    shortcut: 'Ctrl+1',
                  ),
                  tab(
                    _Section.chats,
                    uiText('Новые'),
                    Icons.mark_chat_unread_outlined,
                    filter: 'unread',
                    count: unread?.length,
                  ),
                  tab(
                    _Section.chats,
                    uiText('Каналы'),
                    Icons.campaign_outlined,
                    filter: 'channels',
                    count: unread?.where((c) => c.isChannel).length,
                  ),
                  for (final f in folders)
                    tab(
                      _Section.chats,
                      f.name,
                      f.fromMax ? Icons.cloud_outlined : Icons.folder_outlined,
                      filter: 'folder/${f.id}',
                      count: unread?.where(f.contains).length,
                    ),
                  tab(
                    _Section.chats,
                    uiText('Архив'),
                    Icons.inventory_2_outlined,
                    filter: 'archive',
                  ),
                  const Divider(height: 22),
                  tab(
                    _Section.contacts,
                    uiText('Контакты'),
                    Icons.people_alt_rounded,
                    shortcut: 'Ctrl+2',
                  ),
                  tab(
                    _Section.calls,
                    uiText('Звонки'),
                    Icons.call_rounded,
                    shortcut: 'Ctrl+3',
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: uiText('Выбрать профиль'),
              icon: const Icon(Icons.manage_accounts_outlined),
              onPressed: _accounts,
            ),
            tab(
              _Section.settings,
              uiText('Настройки'),
              Icons.settings_outlined,
              key: const ValueKey('desktopSettings'),
              shortcut: 'Ctrl+,',
            ),
          ],
        ),
      ),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1, control: true):
            () => _show(_Section.chats),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true):
            () => _show(_Section.contacts),
        const SingleActivator(LogicalKeyboardKey.digit3, control: true):
            () => _show(_Section.calls),
        const SingleActivator(LogicalKeyboardKey.comma, control: true):
            () => _show(_Section.settings),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): _search,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            () => _chatKey.currentState?.searchFromKeyboard(),
        const SingleActivator(LogicalKeyboardKey.keyR, control: true):
            () => _chatKey.currentState?.replyFromKeyboard(),
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
      },
      child: Focus(
        autofocus: true,
        focusNode: _keyboard,
        child: Scaffold(
          body: Row(
            children: [
              rail,
              const VerticalDivider(width: 1),
              Expanded(
                child:
                    _section == _Section.settings
                        ? const SettingsScreen()
                        : DesktopPane(
                          selectedChat: _chat,
                          selectChat: _selectChat,
                          selectFilter: (value) => _show(_Section.chats, value),
                          newChat: () => _show(_Section.contacts),
                          filter: active,
                          searchRequest: _searchRequest,
                          child: LayoutBuilder(
                            builder: (context, bounds) {
                              final maxWidth = (bounds.maxWidth - 405).clamp(
                                285.0,
                                560.0,
                              );
                              final width = _listWidth.clamp(285.0, maxWidth);
                              return Row(
                                children: [
                                  SizedBox(
                                    width: width,
                                    child: switch (_section) {
                                      _Section.calls => const CallsListScreen(),
                                      _Section.contacts =>
                                        const ContactsScreen(),
                                      _ => const ChatsListScreen(),
                                    },
                                  ),
                                  MouseRegion(
                                    cursor: SystemMouseCursors.resizeLeftRight,
                                    child: GestureDetector(
                                      key: const ValueKey('desktopDivider'),
                                      behavior: HitTestBehavior.opaque,
                                      onDoubleTap:
                                          () =>
                                              setState(() => _listWidth = 348),
                                      onHorizontalDragUpdate:
                                          (d) => setState(() {
                                            _listWidth = (_listWidth.clamp(
                                                      285.0,
                                                      maxWidth,
                                                    ) +
                                                    d.delta.dx)
                                                .clamp(285.0, maxWidth);
                                          }),
                                      child: const VerticalDivider(
                                        width: 7,
                                        thickness: 1,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child:
                                        _chat == null
                                            ? const _EmptyConversation()
                                            : ChatScreen(
                                              key: _chatKey,
                                              chatId: _chat!,
                                              title: _title,
                                            ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation();
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLow,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Image.asset(
                'assets/icon/maxim_icon.png',
                width: 80,
                height: 80,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'MAXIM',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: DesktopPane.maybeOf(context)!.newChat,
              icon: const Icon(Icons.edit_square, size: 19),
              label: Text(uiText('Новый чат')),
            ),
            const SizedBox(height: 6),
            Text(
              '${uiText("Поиск чатов")}   Ctrl+K',
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
