import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dial_countries.dart';
import 'package:maxim_messenger/l10n/strings.dart';

void main() {
  DialCountry country(String iso) =>
      dialCountries.singleWhere((c) => c.iso == iso);

  test('Each dialing region has a unique ID and all seven names', () {
    expect(dialCountries, hasLength(245));
    expect(dialCountries.map((c) => c.iso).toSet(), hasLength(245));
    for (final c in dialCountries) {
      expect(c.iso, matches(r'^[A-Z]{2}$'));
      expect(c.code, matches(r'^[1-9][0-9]{0,2}$'));
      expect(c.nationalPrefix, matches(r'^[0-9]*$'));
      expect(c.nationalLengths, isNotEmpty);
      expect(c.nationalLengths, containsAll(c.mobileLengths));
      for (final lang in languageNames.keys) {
        expect(c.name(lang).trim(), isNotEmpty, reason: '${c.iso} / $lang');
      }
    }
  });

  test('Names follow app locale order, including regional language tags', () {
    final ru = country('RU');
    expect(languageNames.keys.map(ru.name), [
      'Россия',
      'Russia',
      'Rusia',
      'Rússia',
      'Russie',
      'Rossiya',
      'Расія',
    ]);
    expect(ru.name('pt_BR'), 'Rússia');
    expect(ru.name('en-US'), 'Russia');
    expect(ru.name('unknown'), 'Россия');
  });

  test('A shared calling code preserves distinct regions, main one first', () {
    List<String> sharing(String code) =>
        dialCountries.where((c) => c.code == code).map((c) => c.iso).toList();
    expect(sharing('7'), ['RU', 'KZ']);
    expect(sharing('1').first, 'US');
    expect(sharing('1'), containsAll(['CA', 'PR']));
    expect(sharing('44').first, 'GB');
  });

  test('Mobile lengths exclude domestic trunk prefixes', () {
    for (final iso in ['RU', 'KZ']) {
      expect(country(iso).mobileLengths, [10]);
      expect(country(iso).nationalPrefix, '8');
    }
    expect(country('BY').code, '375');
    expect(country('BY').mobileLengths, [9]);
    expect(country('BY').nationalPrefix, '8');
    expect(country('UZ').code, '998');
    expect(country('UZ').mobileLengths, [9]);
    expect(country('UZ').nationalPrefix, isEmpty);
    expect(country('IT').nationalPrefix, isEmpty);
    expect(country('FR').nationalPrefix, '0');
    expect(country('BR').mobileLengths, [10, 11]);
    expect(country('TA').mobileLengths, isEmpty);
  });
}
