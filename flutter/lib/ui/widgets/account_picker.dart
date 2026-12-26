import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../state/session_controller.dart';
import 'account_card.dart';
import 'max_avatar.dart';

/// The login form remains in place if the user dismisses the sheet.
class SavedAccountsButton extends ConsumerWidget {
  const SavedAccountsButton({super.key, required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(savedAccountsProvider);
    if (accounts.valueOrNull?.isNotEmpty != true) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: TextButton.icon(
        onPressed: enabled ? () => showAccountPicker(context) : null,
        icon: const Icon(Icons.switch_account_outlined),
        label: Text(uiText("Выбрать профиль"), textAlign: TextAlign.center),
      ),
    );
  }
}

Future<void> showAccountPicker(BuildContext context, {int? currentId}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder:
        (sheet) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    uiText("Профили"),
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                ),
                AccountPicker(currentId: currentId, inSheet: true),
              ],
            ),
          ),
        ),
  );
}

/// Settings already have the current profile header. The long-press menu
/// shows the same actions plus a checkmark next to the active account.
class AccountPicker extends ConsumerStatefulWidget {
  const AccountPicker({
    super.key,
    required this.currentId,
    this.inSheet = false,
  });

  final int? currentId;
  final bool inSheet;

  @override
  ConsumerState<AccountPicker> createState() => _AccountPickerState();
}

class _AccountPickerState extends ConsumerState<AccountPicker> {
  bool _busy = false;
  String? _error;

  Future<void> _select(int? id) async {
    if (_busy || id == widget.currentId) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    bool success;
    try {
      final session = ref.read(sessionProvider.notifier);
      success =
          id == null
              ? await session.addAccount()
              : await session.switchAccount(id);
    } catch (_) {
      success = false;
    }
    // A successful selection replaces the entire session, including the
    // navigator. Never pop a route on the newly selected account.
    if (!mounted || success) return;
    setState(() {
      _busy = false;
      _error =
          id == null
              ? uiText("Не удалось добавить профиль. Попробуйте ещё раз.")
              : uiText("Не удалось переключить профиль. Попробуйте ещё раз.");
    });
  }

  Widget _profile(AccountSummary account) {
    final current = widget.currentId == account.id;
    final name = account.name.trim();
    final label =
        name.isEmpty || RegExp(r'^[+()\d .\-]{7,}$').hasMatch(name)
            ? uiText("Профиль")
            : name;
    final phone =
        RegExp(r'^•••• [0-9]{4}$').hasMatch(account.phone)
            ? account.phone
            : uiText("Код сверки  {0}", [profileCheckCode(account.id)]);
    return ListTile(
      selected: current,
      leading: MaxAvatar(name: label, seed: account.id, radius: 20),
      title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(phone),
      trailing:
          current
              ? Icon(
                Icons.check_rounded,
                semanticLabel: uiText("Текущий профиль"),
              )
              : const Icon(Icons.swap_horiz_rounded),
      onTap: current || _busy ? null : () => _select(account.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final id = widget.currentId;
    final accounts = ref.watch(savedAccountsProvider);
    final items = accounts.valueOrNull ?? const <AccountSummary>[];
    final others = items.where((item) => item.id != id);
    if (accounts.hasError) {
      return ListTile(
        title: Text(uiText("Не удалось загрузить профили.")),
        trailing: IconButton(
          icon: const Icon(Icons.refresh_rounded),
          tooltip: uiText("Повторить"),
          onPressed: () => ref.invalidate(savedAccountsProvider),
        ),
      );
    }
    if (accounts.isLoading) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: LinearProgressIndicator(),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.inSheet)
          for (final item in items.where((item) => item.id == id))
            _profile(item),
        for (final item in others) _profile(item),
        if (id != null && others.isEmpty)
          ListTile(
            leading: const Icon(Icons.person_add_alt_1_outlined),
            title: Text(uiText("Добавить профиль")),
            textColor: colors.primary,
            iconColor: colors.primary,
            onTap: _busy ? null : () => _select(null),
          ),
        if (widget.inSheet || others.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(
              uiText("Уведомления приходят только для активного профиля."),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(_error!, style: TextStyle(color: colors.error)),
          ),
      ],
    );
  }
}
