import '../../core/attachment_uri.dart';

String? displayAvatarUrl(Map data) {
  for (final field in [
    'baseUrl',
    'avatarUrl',
    'iconUrl',
    'avatar',
    'photo',
    'icon',
  ]) {
    final raw = data[field];
    final uri = trustedAttachmentUri(
      raw is Map ? raw['baseUrl'] ?? raw['url'] : raw,
    );
    if (uri != null) return uri.toString();
  }
  return null;
}

/// A partial contact update can omit the photo. Only an explicit empty
/// portrait field clears it. A failed URL check is not a deletion signal.
bool isAvatarRemoved(Map data) {
  if (displayAvatarUrl(data) != null) return false;
  for (final key in const ['baseUrl', 'avatarUrl']) {
    if (!data.containsKey(key)) continue;
    final value = data[key];
    return value == null || value is String && value.trim().isEmpty;
  }
  return false;
}

String? _text(Object? value) {
  if (value is! String) return null;
  final name = value.trim();
  return name.isEmpty ? null : name;
}

String? _name(Map entry) {
  final parts = [
    _text(entry['firstName']),
    _text(entry['lastName']),
  ].whereType<String>().join(' ');
  return _text(parts) ?? _text(entry['name']);
}

/// Mirror the desktop contact reader. A saved alias wins only when MAX
/// confirms address-book membership and supplies one unambiguous alias.
String? displayContactName(Map<String, Object?> m) {
  final names = m['names'];
  final flags = m['flags'];
  if (names is List &&
      flags is int &&
      flags >= -2147483648 &&
      flags <= 2147483647 &&
      (flags & 512) != 0) {
    final aliases = names.whereType<Map>().where((e) => e['type'] == 'CUSTOM');
    final alias = aliases.length == 1 ? _name(aliases.single) : null;
    if (alias != null) return alias;
  }
  final direct = _name(m);
  if (direct != null) return direct;
  if (names is List) {
    for (final entry in names) {
      final name = entry is Map ? _name(entry) : _text(entry);
      if (name != null) return name;
    }
  }
  return null;
}
