part of 'secure_storage.dart';

class AccountLimitReached implements Exception {
  const AccountLimitReached();
}

class MobileAccountAlreadySaved implements Exception {
  const MobileAccountAlreadySaved();
}

/// Only this projection leaves the login layer. Never expose session keys to
/// widgets, logs, an account menu, or a list of items in plain preferences.
class AccountSummary {
  const AccountSummary({
    required this.id,
    required this.name,
    required this.phone,
  });

  final int id;
  final String name;
  final String phone;
}

String _safeName(String? value) {
  final text =
      value
          ?.replaceAll(
            RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
            ' ',
          )
          .trim() ??
      '';
  if (RegExp(r'^[+()\s\d-]{7,}$').hasMatch(text)) return '';
  return String.fromCharCodes(text.runes.take(100));
}

String _safePhone(String? value) =>
    value != null && RegExp(r'^•••• [0-9]{4}$').hasMatch(value) ? value : '';

/// One immutable read for a restore, including older single-profile installs.
class StoredLogin {
  const StoredLogin._(this.owner, this.kind, this.token);
  final int? owner;
  final String? kind;
  final String token;
}

class _SavedLogin {
  _SavedLogin(this.summary, this.kind, this.token) {
    if (summary.id <= 0 ||
        !const {'android', 'ios', 'web'}.contains(kind) ||
        token.isEmpty ||
        token.length > 65536) {
      throw const FormatException('Invalid profile');
    }
  }

  final AccountSummary summary;
  final String kind;
  final String token;

  Map<String, Object> toJson() => {
    'id': summary.id,
    'name': summary.name,
    'phone': summary.phone,
    'kind': kind,
    'token': token,
  };
}

/// Keep the selector, session type, verified owner and credentials together.
/// A switch is a single secure write. No temporarily swapped token/ID pairs.
class _AccountBook {
  _AccountBook(this.active, this.entries) {
    if (entries.length > 2 ||
        (active != null && !entries.containsKey(active))) {
      throw const FormatException('Invalid profile selection');
    }
  }

  final int? active;
  final Map<int, _SavedLogin> entries;
  _SavedLogin? get selected => entries[active];

  factory _AccountBook.decode(String encoded) {
    try {
      final object = jsonDecode(encoded) as Map;
      if (object['v'] != 1 || !object.containsKey('active')) {
        throw const FormatException();
      }
      final entries = <int, _SavedLogin>{};
      for (final item in object['profiles'] as List) {
        final id = item['id'] as int;
        if (entries.containsKey(id)) throw const FormatException();
        entries[id] = _SavedLogin(
          AccountSummary(
            id: id,
            name: _safeName(item['name'] as String?),
            phone: _safePhone(item['phone'] as String?),
          ),
          item['kind'] as String,
          item['token'] as String,
        );
      }
      return _AccountBook(object['active'] as int?, entries);
    } catch (_) {
      // A JSON error can include the contents of the secure record.
      throw const FormatException('Unreadable profile list');
    }
  }

  String encode() => jsonEncode({
    'v': 1,
    'active': active,
    'profiles': entries.values.map((entry) => entry.toJson()).toList(),
  });
}
