part of 'max_client.dart';

final _loginContacts = Expando<LoginContacts>();

extension LoginContactsClient on MaxClient {
  LoginContacts get loginContacts => _loginContacts[this] ??= LoginContacts._();
}

/// A single account's current LOGIN page. This never creates local contacts
/// or chats and never writes the user's account address book to disk.
final class LoginContacts {
  LoginContacts._();

  final _changes = StreamController<void>.broadcast();
  final _people = <int, MaxContact>{};
  final _unavailable = <int>{};
  final _hiddenLocally = <int>{};
  int? _owner;

  Stream<void> get changes => _changes.stream;
  bool get closed => _changes.isClosed;

  void _replace(int owner, Object? rows) {
    if (closed) return;
    if (_owner != owner) {
      _hiddenLocally.clear();
      _unavailable.clear();
    }
    _owner = owner;
    _people.clear();
    final removed = <int>{};
    if (rows is List) {
      for (final row in rows.whereType<Map>()) {
        final record = row['contact'] ?? row;
        if (record is! Map) continue;
        final id = maxWireInt(record['id']);
        if (id == null || id <= 0 || id == owner) continue;
        // A tombstone wins even if a stale copy occurs later in this page.
        if (!_availableContact(record) ||
            !identical(record, row) && !_availableContact(row)) {
          removed.add(id);
          _people.remove(id);
          continue;
        }
        if (removed.contains(id)) continue;
        final person = readProfile(id, record);
        if (person != null) _people[id] = person;
      }
    }
    // Don't resurface a stale local row just because a later page omitted
    // an earlier removal. A new visible record may restore it.
    _unavailable
      ..addAll(removed)
      ..removeAll(_people.keys);
    _changes.add(null);
  }

  static String? _profilePhone(Object? raw) {
    try {
      final number = _wirePhone(raw);
      if (number == null || number.isEmpty) return null;
      // MAX can send a numeric international number without its '+'.
      return contactPhone('+$number') ?? contactPhone(number);
    } on MaxError {
      // A masked or malformed phone must not abort the entire login.
      return null;
    }
  }

  /// Pure projection of a visible profile. Search results omit phone numbers.
  static MaxContact? readProfile(
    int id,
    Map record, {
    bool includePhone = true,
  }) {
    if (id <= 0 || !_availableContact(record)) return null;
    final saved = _inAddressBook(record);
    final names = record['names'];
    final variants = <String>{};
    String? custom;
    if (names is List && names.length <= 256) {
      final entries = names.whereType<Map>();
      final named =
          saved && entries.where((m) => m['type'] == 'CUSTOM').length == 1;
      for (final entry in entries) {
        final type = entry['type'];
        if (type != null && type != 'ONEME' && type != 'CUSTOM') continue;
        final label = displayContactName({
          'firstName': entry['firstName'],
          'lastName': entry['lastName'],
          'name': entry['name'],
        });
        if (label == null) continue;
        if (type == 'CUSTOM') {
          if (named) custom = label;
        } else {
          variants.add(label);
        }
      }
    }
    final direct = displayContactName({
      'firstName': record['firstName'],
      'lastName': record['lastName'],
      'name': record['name'],
    });
    if (direct != null) variants.add(direct);
    final name = custom ?? direct ?? variants.firstOrNull;
    final phone = includePhone ? _profilePhone(record['phone']) : null;
    if (name == null && phone == null) return null;
    variants.remove(name);
    return MaxContact(
      id: id,
      name: name,
      phone: phone,
      avatarUrl: displayAvatarUrl(record),
      aliases: List.unmodifiable(variants),
      savedInMax: saved,
    );
  }

  /// Called only after MAX has confirmed a write for this session.
  void remember(MaxContact contact) {
    if (closed ||
        !contact.savedInMax ||
        contact.id <= 0 ||
        contact.id == _owner) {
      return;
    }
    _hiddenLocally.remove(contact.id);
    _unavailable.remove(contact.id);
    _people[contact.id] = contact;
    _changes.add(null);
  }

  void hideLocally(int id) {
    if (!closed) _hiddenLocally.add(id);
  }

  List<MaxContact> merge(List<MaxContact> local) {
    if (closed) return const [];
    final byId = <int, MaxContact>{
      for (final contact in local)
        if (contact.id != _owner && !_unavailable.contains(contact.id))
          contact.id: contact,
    };
    for (final person in _people.values) {
      final cached = byId[person.id];
      if (cached == null) {
        if (!_hiddenLocally.contains(person.id)) byId[person.id] = person;
        continue;
      }
      final name = person.name ?? cached.name;
      final aliases = {
        ...person.aliases,
        ...cached.aliases,
        if (cached.name != null) cached.name!,
      }..remove(name);
      byId[person.id] = MaxContact(
        id: person.id,
        name: name,
        phone: person.phone ?? cached.phone,
        avatarUrl: person.avatarUrl ?? cached.avatarUrl,
        aliases: List.unmodifiable(aliases),
        savedInMax: person.savedInMax || cached.savedInMax,
      );
    }
    return byId.values.toList();
  }

  void _close() {
    _people.clear();
    _unavailable.clear();
    _hiddenLocally.clear();
    _owner = null;
    _changes.add(null);
    unawaited(_changes.close());
  }
}
