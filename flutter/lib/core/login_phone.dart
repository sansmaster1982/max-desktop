import 'dial_countries.dart';

DialCountry countryForRegion(String? region) {
  final iso = region?.toUpperCase();
  return dialCountries.firstWhere(
    (c) => c.iso == iso,
    orElse: () => dialCountries.firstWhere((c) => c.iso == 'RU'),
  );
}

final _separators = RegExp(r'[() .\t\u00a0\u202f-]');
final _digits = RegExp(r'^[0-9]+$');

/// Keep complete international numbers intact, including the plus sign, while
/// they are being edited. No input operation requests a code.
class LoginPhone {
  const LoginPhone(this.country, this.national, this.full, this.hasPrefix);

  final DialCountry country;
  final String national;
  final String full;
  final bool hasPrefix;

  // Keep the existing international input path for numbers outside the
  // catalogue. Only local input uses this country's length rules.
  bool get fitsNationalPlan =>
      _digits.hasMatch(national) &&
      (country.code == '7'
          ? national.length == 10
          : country.nationalLengths.isEmpty ||
              country.nationalLengths.contains(national.length));

  factory LoginPhone.parse(String input, DialCountry selected) {
    final raw = input.trim();
    final digits = raw.replaceAll(_separators, '');
    final code = selected.code;
    if (digits.startsWith('+')) {
      final number = digits.substring(1);
      if (_digits.hasMatch(number)) {
        final match =
            dialCountries.where((c) => number.startsWith(c.code)).firstOrNull;
        if (match != null) {
          final local = number.substring(match.code.length);
          var country = match.code == code ? selected : match;
          if (match.code == '7') country = _region7(local, country);
          return LoginPhone(country, local, digits, true);
        }
      }
      return LoginPhone(selected, raw, raw, true);
    }
    if (!_digits.hasMatch(digits)) {
      return LoginPhone(selected, raw, raw, false);
    }
    var national = digits;
    // Only strip an unambiguous trunk prefix. In particular, the leading
    // zero is part of some Italian numbers and must be preserved.
    if (code == '7' && RegExp(r'^[78]\d{10}$').hasMatch(digits)) {
      national = digits.substring(1);
    } else if (code == '375' && RegExp(r'^80\d{9}$').hasMatch(digits)) {
      national = digits.substring(2);
    } else if (!selected.nationalLengths.contains(digits.length)) {
      for (final prefix in [selected.nationalPrefix, code]) {
        if (prefix.isNotEmpty &&
            digits.startsWith(prefix) &&
            selected.nationalLengths.contains(digits.length - prefix.length)) {
          national = digits.substring(prefix.length);
          break;
        }
      }
    }
    final inferred = code == '7' ? _region7(national, selected) : selected;
    return LoginPhone(
      inferred,
      national,
      '+$code$national',
      national != digits,
    );
  }

  static DialCountry _region7(String national, DialCountry current) {
    if (national.length != 10) return current;
    if (national.startsWith('7')) return countryForRegion('KZ');
    if (RegExp(r'^[3489]').hasMatch(national)) return countryForRegion('RU');
    return current;
  }
}
