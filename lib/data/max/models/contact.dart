import 'package:equatable/equatable.dart';

import '../contact_name.dart';

final _spaces = RegExp(r'\s+');
final _formatMarks = RegExp(r'[\u00ad\u200b\u200e\u200f\u2060\ufeff]');
final _dialString = RegExp(r'^\+?[0-9\s().\-\u2010-\u2015\u2212]+$');
final _nonDigits = RegExp(r'\D');

// Pasting from a phone book can include a tel: URI, soft hyphens or
// direction marks. Never extract a number from a name, extension or message.
String _dialValue(String raw) {
  var value = raw.replaceAll(_formatMarks, '').trim();
  if (value.toLowerCase().startsWith('tel:')) value = value.substring(4).trim();
  return value.replaceFirst('＋', '+');
}

String _digits(String value) {
  if (!_dialString.hasMatch(value)) return '';
  final digits = value.replaceAll(_nonDigits, '');
  if (digits.length == 11 && digits.startsWith('8') && !value.startsWith('+')) {
    return '7${digits.substring(1)}';
  }
  return digits;
}

String contactPhoneDraft(String raw) {
  final value = _dialValue(raw);
  return _digits(value).isEmpty ? '' : value;
}

String? contactPhone(String raw) {
  final value = _dialValue(raw);
  var digits = _digits(value);
  if (!value.startsWith('+')) {
    if (digits.length == 10 &&
        !digits.startsWith('7') &&
        !digits.startsWith('8')) {
      digits = '7$digits';
    }
    if (digits.length < 11) return null;
  }
  if (digits.length < 8 ||
      digits.length > 15 ||
      digits.startsWith('0') ||
      (digits.startsWith('7') && digits.length != 11)) {
    return null;
  }
  return '+$digits';
}

String _foldName(String text) => text
    .replaceAll(_formatMarks, '')
    .trim()
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(_spaces, ' ');

bool Function(String?) contactNameMatcher(String query) {
  final words = _foldName(query).split(' ');
  return (name) {
    final folded = _foldName(name ?? '');
    return words.every(folded.contains);
  };
}

List<MaxContact> filterContacts(List<MaxContact> all, String query) {
  final q = _foldName(query);
  if (q.isEmpty) return all;
  final value = _dialValue(q);
  final digits = _digits(value);
  final complete = contactPhone(query);
  final matchesName = contactNameMatcher(q);
  final localPrefix =
      digits.startsWith('8') &&
      !value.startsWith('+') &&
      digits.length > 1 &&
      digits.length < 11;
  return all.where((c) {
    if (digits.isEmpty) {
      return matchesName(c.name) || c.aliases.any(matchesName);
    }
    if (complete == null && _foldName(c.name ?? '').contains(q)) return true;
    final phone = c.phone ?? '';
    final candidate = _digits(contactPhone(phone) ?? _dialValue(phone));
    if (candidate.isEmpty) return false;
    if (complete != null) return complete == '+$candidate';
    if (digits.length >= 11) return digits == candidate;
    if (value.startsWith('+')) return candidate.startsWith(digits);
    return candidate.contains(digits) ||
        (localPrefix && candidate.startsWith('7${digits.substring(1)}'));
  }).toList();
}

class MaxContact extends Equatable {
  final int id;
  final String? name;
  final String? phone;
  final String? avatarUrl;
  // Account-specific names and membership belong to the current login.
  // They must not become durable attributes of a locally saved phone number.
  final List<String> aliases;
  final bool savedInMax;

  const MaxContact({
    required this.id,
    this.name,
    this.phone,
    this.avatarUrl,
    this.aliases = const [],
    this.savedInMax = false,
  });

  factory MaxContact.fromMap(Map<String, dynamic> m) {
    return MaxContact(
      id: (m['id'] as num).toInt(),
      name: displayContactName(m),
      phone: m['phone']?.toString(),
      avatarUrl: displayAvatarUrl(m),
    );
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'phone': phone,
    'avatar_url': avatarUrl,
  };

  factory MaxContact.fromDbRow(Map<String, Object?> r) => MaxContact(
    id: r['id'] as int,
    name: r['name'] as String?,
    phone: r['phone'] as String?,
    avatarUrl: r['avatar_url'] as String?,
  );

  @override
  List<Object?> get props => [id, name, phone, avatarUrl, aliases, savedInMax];
}
