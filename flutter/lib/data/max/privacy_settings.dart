// Only fields observed in MAXIM Desktop's CONFIG.user contract. Never infer a
// user's current choice or a disabled protection from an omitted field.
const _restrictions = {
  'SEARCH_BY_PHONE': 'CONTACTS',
  'INCOMING_CALL': 'CONTACTS',
  'CHATS_INVITE': 'CONTACTS',
  'CONTENT_LEVEL_ACCESS': true,
};
final _editable = {..._restrictions.keys, 'HIDDEN', 'PHONE_NUMBER_PRIVACY'};
final _known = {..._editable, 'SAFE_MODE', 'FAMILY_PROTECTION'};

bool _allowed(
  String key,
  Object? value, {
  bool writing = false,
}) => switch (key) {
  'SAFE_MODE' || 'HIDDEN' || 'CONTENT_LEVEL_ACCESS' => value is bool,
  'FAMILY_PROTECTION' =>
    value is String && const {'OFF', 'ADMIN', 'MANAGEABLE'}.contains(value),
  'SEARCH_BY_PHONE' =>
    value is String && (value == 'ALL' || value == 'CONTACTS'),
  // Desktop can display NOBODY for calls/invites but offers it for
  // selection only for phone-number visibility.
  'INCOMING_CALL' || 'CHATS_INVITE' || 'PHONE_NUMBER_PRIVACY' =>
    value is String &&
        (value == 'ALL' ||
            value == 'CONTACTS' ||
            (value == 'NOBODY' && (!writing || key == 'PHONE_NUMBER_PRIVACY'))),
  _ => false,
};

bool canUpdatePrivacySetting(Map<String, Object> settings, String key) {
  if (!_editable.contains(key) || !_allowed(key, settings[key])) return false;
  if (!_restrictions.containsKey(key)) return true;
  if (settings[key] == 'NOBODY') return false;
  return settings['SAFE_MODE'] == false &&
      const {'OFF', 'ADMIN'}.contains(settings['FAMILY_PROTECTION']);
}

bool isPrivacyChoice(String key, Object value) =>
    _editable.contains(key) && _allowed(key, value, writing: true);

/// Never broaden an existing NOBODY restriction. This is an ordinary patch
/// to separate options, not a change to SAFE_MODE itself.
Map<String, Object>? privacyRestrictions(Map<String, Object> current) {
  final patch = <String, Object>{};
  for (final entry in _restrictions.entries) {
    if ((entry.key == 'INCOMING_CALL' || entry.key == 'CHATS_INVITE') &&
        current[entry.key] == 'NOBODY') {
      continue;
    }
    if (!canUpdatePrivacySetting(current, entry.key)) return null;
    final before = current[entry.key];
    if (before != entry.value) {
      patch[entry.key] = entry.value;
    }
  }
  return patch;
}

/// A null result is malformed. An empty map is a valid unrelated delta.
/// LOGIN and NOTIF_CONFIG carry config; USER_SETTINGS replies are the
/// config itself and require its hash. Neither the hash nor unrelated
/// fields are retained.
Map<String, Object>? readPrivacyFields(Object? config, {bool ack = false}) {
  if (config is! Map ||
      config['success'] == false ||
      config['ok'] == false ||
      config.containsKey('error') ||
      config.containsKey('errorCode') ||
      (config.containsKey('chats') && config['chats'] is! Map) ||
      (config.containsKey('server') && config['server'] is! Map)) {
    return null;
  }
  final hash = config['hash'];
  if ((ack || config.containsKey('hash')) &&
      (hash is! String || hash.trim().isEmpty)) {
    return null;
  }
  if (!config.containsKey('user')) return const {};
  final user = config['user'];
  if (user is! Map) return null;
  final fields = <String, Object>{};
  for (final key in _known) {
    if (!user.containsKey(key)) continue;
    final value = user[key];
    if (value == null || !_allowed(key, value)) return null;
    fields[key] = value;
  }
  return fields;
}
