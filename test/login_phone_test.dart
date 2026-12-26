import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/login_phone.dart';

void main() {
  test('Sign-in preserves the number and handles shared calling codes', () {
    for (final row in [
      ('RU', '900 123 45 67', '+79001234567', 'RU'),
      ('RU', '8 (900) 123-45-67', '+79001234567', 'RU'),
      ('RU', '7 (900) 123-45-67', '+79001234567', 'RU'),
      ('KZ', '700 123 45 67', '+77001234567', 'KZ'),
      ('RU', '+7 700 123 45 67', '+77001234567', 'KZ'),
      ('BY', '80 29 123 45 67', '+375291234567', 'BY'),
      ('UZ', '90 123 45 67', '+998901234567', 'UZ'),
      ('IT', '02 0000 0000', '+390200000000', 'IT'),
      ('CA', '+1 416 000 0000', '+14160000000', 'CA'),
      ('RU', '(+44) 7700 900000', '+447700900000', 'GB'),
      ('FR', '06 00 00 00 00', '+33600000000', 'FR'),
      ('UZ', '+7 900 123 45 67', '+79001234567', 'RU'),
    ]) {
      final value = LoginPhone.parse(row.$2, countryForRegion(row.$1));
      expect(value.full, row.$3, reason: row.$1);
      expect(value.country.iso, row.$4);
      expect(value.fitsNationalPlan, isTrue);
    }
    expect(countryForRegion(null).iso, 'RU');
    expect(countryForRegion('XX').iso, 'RU');
  });

  test('Malformed local input cannot produce a sign-in request', () {
    for (final input in [
      '',
      '12345',
      '123\n4567890',
      '9abc123456789',
      '+7 12+3',
    ]) {
      expect(
        LoginPhone.parse(input, countryForRegion('RU')).fitsNationalPlan,
        isFalse,
      );
    }
  });
}
