import 'package:flutter/material.dart';
import '../../core/dial_countries.dart';
import '../../l10n/strings.dart';

/// A searchable, offline country list. No location or SIM access.
class DialCountryPicker extends StatefulWidget {
  const DialCountryPicker({super.key, required this.selected});
  final DialCountry selected;

  @override
  State<DialCountryPicker> createState() => _DialCountryPickerState();
}

class _DialCountryPickerState extends State<DialCountryPicker> {
  String query = '';
  String normalize(String text) => text
      .trim()
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp("[’ʻ‘']"), '');

  bool matches(DialCountry country) {
    if (query.isEmpty || query == '+') return true;
    if (RegExp(r'^\+?[0-9]+$').hasMatch(query)) {
      return country.code.startsWith(query.replaceFirst('+', ''));
    }
    if (country.iso == 'US' && {'сша', 'usa'}.contains(query)) return true;
    if (country.iso == 'RU' && query == 'рф') return true;
    if (country.iso == 'GB' && query == 'uk') return true;
    return country.iso.toLowerCase() == query ||
        {
          uiLanguage,
          'ru',
          'en',
        }.any((lang) => normalize(country.name(lang)).contains(query));
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final colors = Theme.of(context).colorScheme;
    final rows =
        dialCountries.where(matches).toList()..sort((a, b) {
          if (query.isEmpty) {
            if (a == widget.selected) return b == a ? 0 : -1;
            if (b == widget.selected) return 1;
          }
          return normalize(
            a.name(uiLanguage),
          ).compareTo(normalize(b.name(uiLanguage)));
        });
    final compact =
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom <
        300;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 456, maxHeight: 570),
        child: Column(
          children: [
            if (!compact)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 6, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        uiText('Страна или регион'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    const CloseButton(),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: TextField(
                key: const ValueKey('dialSearch'),
                autofocus: MediaQuery.sizeOf(context).width >= 750,
                decoration: InputDecoration(
                  hintText: uiText('Название или код страны'),
                  prefixIcon:
                      compact ? const CloseButton() : const Icon(Icons.search),
                  isDense: true,
                ),
                textInputAction: TextInputAction.search,
                onSubmitted: (_) {
                  if (rows.length == 1) Navigator.pop(context, rows.single);
                },
                onChanged: (value) => setState(() => query = normalize(value)),
              ),
            ),
            Expanded(
              child:
                  rows.isEmpty
                      ? Center(child: Text(uiText('Ничего не найдено')))
                      : ListView.builder(
                        key: ValueKey(query),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: rows.length,
                        itemBuilder: (context, index) {
                          final country = rows[index];
                          final selected = country == widget.selected;
                          return ListTile(
                            key: ValueKey('dial-${country.iso}'),
                            selected: selected,
                            selectedTileColor: colors.primary.withValues(
                              alpha: .08,
                            ),
                            leading: SizedBox(
                              width: 32,
                              child:
                                  selected
                                      ? const Icon(Icons.check_rounded)
                                      : Text(
                                        country.iso,
                                        style:
                                            Theme.of(
                                              context,
                                            ).textTheme.labelMedium,
                                      ),
                            ),
                            title: Text(country.name(uiLanguage)),
                            trailing: Text(
                              '+${country.code}',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            onTap: () => Navigator.pop(context, country),
                          );
                        },
                      ),
            ),
          ],
        ),
      ),
    );
  }
}
