import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import '../widgets/account_picker.dart';
import 'chats_list_screen.dart';
import 'calls_list_screen.dart';
import 'contacts_screen.dart';
import 'settings_screen.dart';
import 'desktop_shell.dart';

class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> {
  int _index = 2;
  static const _pages = <Widget>[
    ContactsScreen(),
    CallsListScreen(),
    ChatsListScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    if (defaultTargetPlatform == TargetPlatform.windows &&
        MediaQuery.sizeOf(context).width >= 790) {
      return const DesktopShell();
    }
    final unread = ref.watch(
      chatsListProvider.select(
        (state) =>
            state.valueOrNull
                ?.where(
                  (chat) =>
                      !chat.isHidden &&
                      !chat.isArchived &&
                      chat.unreadCount > 0,
                )
                .length ??
            0,
      ),
    );
    return PopScope(
      canPop: _index == 2,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _index != 2) setState(() => _index = 2);
      },
      child: Scaffold(
        body: IndexedStack(
          index: _index,
          children: [
            for (var i = 0; i < _pages.length; i++)
              TickerMode(enabled: i == _index, child: _pages[i]),
          ],
        ),
        bottomNavigationBar: MaxNavigation(
          index: _index,
          unreadChats: unread,
          onHoldSettings: () {
            final id = ref.read(maxClientProvider).myProfileId;
            if (id != null && id > 0) showAccountPicker(context, currentId: id);
          },
          onSelect: (i) {
            if (i == _index) return;
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _index = i);
          },
        ),
      ),
    );
  }
}

class MaxNavigation extends StatelessWidget {
  const MaxNavigation({
    super.key,
    required this.index,
    required this.unreadChats,
    required this.onSelect,
    this.onHoldSettings,
  });
  final int index;
  final int unreadChats;
  final ValueChanged<int> onSelect;
  final VoidCallback? onHoldSettings;

  static List<(_Tab, String)> get _items => [
    (_Tab.contacts, uiText("Контакты")),
    (_Tab.calls, uiText("Звонки")),
    (_Tab.chats, uiText("Чаты")),
    (_Tab.settings, uiText("Настройки")),
  ];
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final colors = Theme.of(context).colorScheme;
    final dim =
        colors.brightness == Brightness.dark
            ? const Color(0xff7c7c7f)
            : const Color(0xff8c9199);
    final dimLabel =
        colors.brightness == Brightness.dark
            ? const Color(0xffababaf)
            : const Color(0xff727780);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        systemNavigationBarColor: colors.surface,
        systemNavigationBarContrastEnforced: false,
        systemNavigationBarIconBrightness:
            colors.brightness == Brightness.dark
                ? Brightness.light
                : Brightness.dark,
      ),
      child: Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                for (final (i, item) in _items.indexed)
                  Expanded(
                    child: Semantics(
                      selected: i == index,
                      button: true,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => onSelect(i),
                        onLongPress:
                            item.$1 == _Tab.settings ? onHoldSettings : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Badge(
                                isLabelVisible:
                                    item.$1 == _Tab.chats && unreadChats > 0,
                                backgroundColor: Colors.transparent,
                                padding: EdgeInsets.zero,
                                offset: const Offset(6, -5),
                                textColor: Colors.white,
                                label: Container(
                                  alignment: Alignment.center,
                                  constraints: const BoxConstraints(
                                    minHeight: 20,
                                    minWidth: 20,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: colors.surface,
                                      width: 1.5,
                                    ),
                                    borderRadius: BorderRadius.circular(15),
                                    color: const Color(0xffd44054),
                                  ),
                                  child: Text(
                                    unreadChats > 99 ? '99+' : '$unreadChats',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      height: 1.1,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                child:
                                    item.$1 == _Tab.contacts
                                        ? Icon(
                                          Icons.people_rounded,
                                          size: 26,
                                          color:
                                              i == index ? colors.primary : dim,
                                        )
                                        : CustomPaint(
                                          size: const Size.square(26),
                                          painter: _TabIcon(
                                            item.$1,
                                            i == index ? colors.primary : dim,
                                            colors.surface,
                                          ),
                                        ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                item.$2,
                                style: TextStyle(
                                  color: i == index ? colors.primary : dimLabel,
                                  fontSize: 10,
                                  height: 1.4,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _Tab { contacts, calls, chats, settings }

class _TabIcon extends CustomPainter {
  const _TabIcon(this.tab, this.color, this.background);
  final _Tab tab;
  final Color color;
  final Color background;

  // Все контуры в координатах 26 × 26. Область нажатия занимает всю вкладку.
  static final _phone =
      Path()
        ..moveTo(3.5, 6.7)
        ..cubicTo(3.5, 3.8, 6.0, 1.3, 8.7, 1.3)
        ..cubicTo(10.3, 1.3, 11.1, 3.1, 11.9, 5.3)
        ..cubicTo(12.7, 7.5, 11.6, 8.4, 10.0, 9.3)
        ..cubicTo(8.7, 10.1, 9.4, 11.9, 10.7, 14.0)
        ..cubicTo(12.1, 16.3, 14.7, 19.2, 16.0, 17.9)
        ..cubicTo(17.2, 16.6, 18.0, 15.1, 20.2, 16.1)
        ..cubicTo(22.8, 17.2, 25.2, 19.0, 24.2, 21.0)
        ..cubicTo(23.3, 23.0, 21.7, 24.6, 19.4, 24.6)
        ..cubicTo(12.0, 24.6, 3.5, 14.8, 3.5, 6.7)
        ..close();

  static final _gear =
      Path()
        ..moveTo(13, 1.5)
        ..cubicTo(16.7, 1.5, 14.3, 7.2, 20.1, 5.9)
        ..cubicTo(22.3, 5.4, 24.5, 8.6, 22.8, 10.4)
        ..quadraticBezierTo(20.3, 13, 22.8, 15.6)
        ..cubicTo(24.5, 17.4, 22.3, 20.6, 20.1, 20.1)
        ..cubicTo(14.3, 18.8, 16.7, 24.5, 13, 24.5)
        ..cubicTo(9.3, 24.5, 11.7, 18.8, 5.9, 20.1)
        ..cubicTo(3.7, 20.6, 1.5, 17.4, 3.2, 15.6)
        ..quadraticBezierTo(5.7, 13, 3.2, 10.4)
        ..cubicTo(1.5, 8.6, 3.7, 5.4, 5.9, 5.9)
        ..cubicTo(11.7, 7.2, 9.3, 1.5, 13, 1.5)
        ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()..color = color;
    if (tab == _Tab.calls) {
      canvas.drawPath(_phone, brush);
      return;
    }
    if (tab == _Tab.settings) {
      canvas.drawPath(_gear, brush);
      canvas.drawCircle(const Offset(13, 13), 4.6, brush..color = background);
      return;
    }
    final bubble =
        Path()
          ..moveTo(8, 20)
          ..quadraticBezierTo(1.5, 20, 1.5, 13.5)
          ..lineTo(1.5, 8.5)
          ..quadraticBezierTo(1.5, 2, 8, 2)
          ..lineTo(18, 2)
          ..quadraticBezierTo(24.5, 2, 24.5, 8.5)
          ..lineTo(24.5, 13.5)
          ..quadraticBezierTo(24.5, 20, 18, 20)
          ..lineTo(14.5, 20)
          ..lineTo(9.7, 24.1)
          ..quadraticBezierTo(8, 25.5, 8, 23.2)
          ..close();
    canvas.drawPath(bubble, brush);
    brush.color = background;
    for (final x in [7.5, 13.0, 18.5]) {
      canvas.drawCircle(Offset(x, 11), 1.55, brush);
    }
  }

  @override
  bool shouldRepaint(_TabIcon oldDelegate) =>
      tab != oldDelegate.tab ||
      color != oldDelegate.color ||
      background != oldDelegate.background;
}
