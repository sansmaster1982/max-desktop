import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/contact.dart';

const _channel = MethodChannel('maxim/phonebook');
typedef _PhoneEntry = ({String name, String number});

Future<List<_PhoneEntry>> _lookup(
  String input, {
  String? phone,
  bool silent = false,
}) async {
  final rows = await _channel.invokeListMethod<dynamic>('lookup', {
    'query': phone ?? input,
    'phone': phone != null,
    if (silent) 'silent': true,
  });
  final found = <_PhoneEntry>{};
  for (final row in rows ?? const []) {
    if (row is! Map || row['number'] is! String) continue;
    final number = contactPhone(row['number'] as String);
    if (number == null || phone != null && number != phone) continue;
    final name = row['name'];
    found.add((name: name is String ? name.trim() : '', number: number));
    if (found.length >= 30) break;
  }
  return found.toList(growable: false);
}

List<_PhoneEntry> _unknown(List<_PhoneEntry> rows, Set<String> knownPhones) {
  if (knownPhones.isEmpty) return rows;
  final known = knownPhones.map(contactPhone).whereType<String>().toSet();
  return rows.where((entry) => !known.contains(entry.number)).toList();
}

/// Mounted only after an explicit name search. Neither the preview nor a
/// selection requests permission, sends a number to MAX or saves a contact.
class PhonebookMatches extends StatefulWidget {
  const PhonebookMatches({
    super.key,
    required this.query,
    required this.onPick,
    required this.knownPhones,
  });

  final String query;
  final void Function(String name, String number) onPick;
  final Set<String> knownPhones;

  @override
  State<PhonebookMatches> createState() => _PhonebookMatchesState();
}

class _PhonebookMatchesState extends State<PhonebookMatches> {
  late Future<List<_PhoneEntry>> _pending = _preview();

  Future<List<_PhoneEntry>> _preview() async {
    final query = widget.query.trim();
    if ((defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS) ||
        query.length < 2 ||
        query.length > 96 ||
        !RegExp(r'\p{L}', unicode: true).hasMatch(query) ||
        contactPhone(query) != null) {
      return const [];
    }
    return _lookup(query, silent: true);
  }

  @override
  void didUpdateWidget(PhonebookMatches oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query.trim() != widget.query.trim()) _pending = _preview();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<_PhoneEntry>>(
    future: _pending,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.shrink();
      }
      final button = PhonebookLookup(
        key: ValueKey(widget.query),
        query: widget.query,
        onPick: widget.onPick,
        knownPhones: widget.knownPhones,
      );
      if (snapshot.hasError) return button;
      final choices = _unknown(snapshot.requireData, widget.knownPhones);
      if (choices.isEmpty) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(uiText("Контакты телефона"), style: theme.textTheme.titleSmall),
          Text(
            uiText(
              "Выберите номер для подстановки. В MAX он уйдёт только по кнопке поиска.",
            ),
            style: theme.textTheme.bodySmall,
          ),
          for (final choice in choices.take(3))
            InkWell(
              onTap: () => widget.onPick(choice.name, choice.number),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 8,
                  children: [
                    Text(
                      choice.name.isEmpty ? uiText("Без имени") : choice.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      choice.number,
                      style: TextStyle(color: theme.colorScheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          if (choices.length > 3) button,
        ],
      );
    },
  );
}

/// The OS looks up one query. Local entries never become chat IDs or
/// network requests, including when MAX cannot resolve a selected number.
class PhonebookLookup extends StatefulWidget {
  const PhonebookLookup({
    super.key,
    required this.query,
    required this.onPick,
    this.knownPhones = const {},
  });

  final String query;
  final void Function(String name, String number) onPick;
  final Set<String> knownPhones;

  @override
  State<PhonebookLookup> createState() => _PhonebookLookupState();
}

class _PhonebookLookupState extends State<PhonebookLookup> {
  bool _busy = false;
  String? _error;

  Future<void> _search() async {
    if (_busy) return;
    final input = widget.query.trim();
    final phone = contactPhone(input);
    FocusScope.of(context).unfocus();
    if (input.length > 96 ||
        input.length < 2 ||
        (phone == null && !RegExp(r'\p{L}', unicode: true).hasMatch(input))) {
      setState(
        () => _error = uiText("Введите фамилию или полный номер телефона."),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    bool active() =>
        mounted &&
        widget.query.trim() == input &&
        ModalRoute.of(context)?.isCurrent == true &&
        TickerMode.of(context);
    try {
      if (defaultTargetPlatform == TargetPlatform.android &&
          !await FlutterContacts.requestPermission(readonly: true)) {
        throw PlatformException(code: 'permission');
      }
      if (!active()) return;
      final rows = await _lookup(input, phone: phone);
      if (!mounted || !active()) return;
      final options = _unknown(rows, widget.knownPhones);
      if (options.isEmpty) {
        setState(
          () =>
              _error = uiText("В доступных контактах телефона совпадений нет."),
        );
        return;
      }
      final selected = await showModalBottomSheet<int>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder:
            (sheet) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(uiText("Контакты телефона")),
                    subtitle: Text(
                      uiText(
                        "Выберите номер для подстановки. В MAX он уйдёт только по кнопке поиска.",
                      ),
                    ),
                  ),
                  for (var i = 0; i < options.length; i++)
                    ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(
                        options[i].name.isEmpty
                            ? uiText("Без имени")
                            : options[i].name,
                      ),
                      subtitle: Text(options[i].number),
                      trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                      onTap: () => Navigator.pop(sheet, i),
                    ),
                  if (rows.length == 30)
                    ListTile(
                      title: Text(
                        uiText("Показаны первые 30 номеров. Уточните запрос."),
                      ),
                    ),
                ],
              ),
            ),
      );
      if (selected != null && active()) {
        final choice = options[selected];
        widget.onPick(choice.name, choice.number);
      }
    } catch (e) {
      if (!active()) return;
      setState(
        () =>
            _error =
                e is PlatformException && e.code == 'permission'
                    ? uiText(
                      "Разрешите доступ к контактам в настройках телефона.",
                    )
                    : uiText("Не удалось открыть контакты телефона."),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      TextButton.icon(
        onPressed: _busy ? null : _search,
        icon: const Icon(Icons.contact_phone_outlined),
        label: Text(
          _busy ? uiText("Поиск в телефоне…") : uiText("Искать в телефоне"),
        ),
      ),
      if (_error != null)
        Text(
          _error!,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ],
  );
}
