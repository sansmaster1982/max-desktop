part of 'max_client.dart';

/// Never send a pasted number, vCard, URL or multiline message as a name.
/// Phone lookup is a different operation with its own explicit confirmation.
final _personChars = RegExp(
  r"^@?[\p{L}\p{M}\p{Nd}\p{Zs}_.’'\-\u2010\u2011]+$",
  unicode: true,
);
final _personLetter = RegExp(r'\p{L}', unicode: true);
final _personDigit = RegExp(r'\p{Nd}', unicode: true);

bool isPeopleQuery(String text) {
  final query = text.trim();
  return query.length >= 2 &&
      query.length <= 100 &&
      _personChars.hasMatch(query) &&
      _personLetter.hasMatch(query) &&
      _personDigit.allMatches(query).length < 7;
}

class ContactWriteUnconfirmed extends MaxError {
  const ContactWriteUnconfirmed() : super('Unconfirmed contact write');
}

bool _contactFailure(Object? data) =>
    data is Map &&
    (data['error'] != null ||
        data['errorCode'] != null ||
        data['ok'] == false ||
        data['success'] == false);

MaxError _contactRejection(Object? data) {
  switch (data is Map ? data['error'] : null) {
    case 'user.not.found':
    case 'contact.not.found':
      return const MaxError('contact.not.found');
    case 'error.add.self':
      return const MaxError('error.add.self');
    case 'error.invalid-phone':
      return const MaxError('error.invalid-phone');
    default:
      return const MaxError('Contact request rejected');
  }
}

const _badContact = MaxError('Invalid contact response');

bool _validFlags(Object? flags) =>
    flags is int && flags >= -2147483648 && flags <= 2147483647;

bool _inAddressBook(Map raw) {
  final flags = raw['flags'];
  return _validFlags(flags) && (flags & 512) != 0;
}

bool _availableContact(Map row) {
  final flags = row['flags'];
  final options = row['options'];
  return !const {
        'REMOVED',
        'DELETED',
        'BLOCKED',
        'HIDDEN',
        'CLOSED',
      }.contains(row['status']) &&
      row['restricted'] != true &&
      row['deleted'] != true &&
      row['blocked'] != true &&
      row['hidden'] != true &&
      (row['accountStatus'] ?? 0) == 0 &&
      (flags == null || _validFlags(flags) && (flags & (2 | 8)) == 0) &&
      !(options is Map && options['BOT'] == true) &&
      !(options is List && options.contains('BOT'));
}

String? _wirePhone(Object? value) {
  if (value == null) return null;
  if (value is String && value.trim().length <= 64) return value.trim();
  if (value is num && value > 0 && value < 1e15 && value == value.truncate()) {
    return value.toInt().toString();
  }
  throw _badContact;
}

/// The server may omit '+' even for international numbers starting with 8.
/// First try the complete international digits, then the local trunk prefix.
bool matchesContactPhone(Object? value, String expected) {
  final phone = _wirePhone(value);
  if (phone == null || phone.isEmpty) return false;
  return (!phone.startsWith('+') && contactPhone('+$phone') == expected) ||
      contactPhone(phone) == expected;
}

final _contactWriters = Expando<bool>();

/// One LOGIN identity per operation. The transport checks it again immediately
/// before writing a frame. A readback must never come from a replacement login.
class ContactDirectory {
  ContactDirectory(this._client, this._send)
    : _owner = _client.myProfileId,
      _session = _client.callSession;

  final MaxClient _client;
  final Future<MaxFrame> Function(Object, int, Map<String, Object?>) _send;
  final int? _owner;
  final Object? _session;

  static const _search = 60;
  static const _create = 41;
  static const _action = 34;

  void checkCurrent() {
    if (_session == null || (_owner ?? 0) <= 0) {
      throw const MaxNotConnected('Contact session');
    }
    if (!identical(_client.callSession, _session) ||
        _owner != _client.myProfileId) {
      throw StateError('Contact session changed');
    }
  }

  Future<Map> _request(int op, Map<String, Object?> body) async {
    checkCurrent();
    final frame = await _send(_session!, op, body);
    checkCurrent();
    final data = frame.decoded;
    if (frame.opcode != op) throw _badContact;
    if (frame.cmd == 3 || (frame.cmd == 1 && _contactFailure(data))) {
      throw _RejectedContact(_contactRejection(data));
    }
    if (frame.cmd != 1 || data is! Map) throw _badContact;
    return data;
  }

  /// WEB 60 ALL can also return chats, channels and bots. A user is nested
  /// under result[].contact.contact. No search result creates a local record.
  Future<List<MaxContact>> searchPeople(String text) async {
    if (!isPeopleQuery(text)) throw const FormatException('Invalid name');
    final page = await _request(_search, {
      'query': text.trim(),
      'count': 40,
      'type': 'ALL',
    });
    final rows = page['result'];
    if (page['total'] is! int || rows is! List || rows.length > 1000) {
      throw _badContact;
    }
    final people = <int, MaxContact>{};
    final excluded = <int>{};
    var unsupported = false;
    for (final row in rows) {
      try {
        if (row is! Map) throw _badContact;
        if (!row.containsKey('contact') &&
            const ['chat', 'channel', 'message'].any(
              (key) => row[key] is Map && maxWireInt(row[key]['id']) != null,
            )) {
          continue;
        }
        final wrapper = row['contact'];
        if (wrapper is! Map ||
            (wrapper.containsKey('restricted') &&
                wrapper['restricted'] is! bool)) {
          throw _badContact;
        }
        final person = _person(wrapper['contact']);
        final id = person['id'] as int;
        if (id == _owner || excluded.contains(id)) continue;
        if (!_availableContact(wrapper) || !_availableContact(person)) {
          excluded.add(id);
          people.remove(id);
          continue;
        }
        final contact = LoginContacts.readProfile(
          id,
          person,
          includePhone: false,
        );
        if (contact == null) throw _badContact;
        people.putIfAbsent(id, () => contact);
      } on MaxError {
        // A single unknown result type cannot hide other valid users.
        unsupported = true;
      }
    }
    if (unsupported && people.isEmpty) throw _badContact;
    return people.values.toList(growable: false);
  }

  Map<String, dynamic> _person(Object? value) {
    if (value is! Map) throw _badContact;
    final id = maxWireInt(value['id']);
    final names = value['names'];
    if (id == null ||
        id <= 0 ||
        value.keys.any((key) => key is! String) ||
        value['updateTime'] is! int ||
        value.containsKey('flags') && !_validFlags(value['flags']) ||
        names is! List ||
        names.length > 256 ||
        names.any(
          (name) =>
              name is! Map ||
              const [
                'firstName',
                'lastName',
                'name',
              ].any((key) => name.containsKey(key) && name[key] is! String),
        )) {
      throw _badContact;
    }
    return {...value.cast<String, dynamic>(), 'id': id};
  }

  void _checkTarget(Map raw, {int? id, String? phone}) {
    if (raw['id'] == _owner ||
        (id != null && raw['id'] != id) ||
        !_availableContact(raw) ||
        (phone != null &&
            raw.containsKey('phone') &&
            !matchesContactPhone(raw['phone'], phone))) {
      throw _badContact;
    }
  }

  Future<Map<String, dynamic>> _read(int id, {String? phone}) async {
    final result = await _request(MaxOp.contactInfo, {
      'contactIds': [id],
    });
    final rows = result['contacts'];
    if (rows is! List || rows.length != 1) throw _badContact;
    final person = _person(rows.single);
    _checkTarget(person, id: id, phone: phone);
    final wirePhone = _wirePhone(person['phone']);
    if (wirePhone != null) {
      person['phone'] = contactPhone('+$wirePhone') ?? contactPhone(wirePhone);
    }
    return person;
  }

  Future<Map<String, dynamic>> addContact(int id) async {
    if (id <= 0 || id == _owner) throw const FormatException('Invalid target');
    return _write(id: id, body: {'contactId': id, 'action': 'ADD'});
  }

  Future<Map<String, dynamic>> createContact({
    required String phone,
    required String firstName,
    required String lastName,
  }) async {
    final number = contactPhone(phone);
    final first = firstName.trim();
    final last = lastName.trim();
    if (number == null ||
        first.isEmpty ||
        [first, last].any(
          (s) =>
              s.length > 60 ||
              RegExp(
                r'[\x00-\x1f\x7f\ud800-\udfff]',
                unicode: true,
              ).hasMatch(s),
        )) {
      throw const FormatException('Invalid contact');
    }
    return _write(
      phone: number,
      body: {
        'phone': number,
        'firstName': first,
        if (last.isNotEmpty) 'lastName': last,
      },
    );
  }

  /// One user action, at most one write. If an ACK is lost or malformed,
  /// report an uncertain result. Never repeat the write automatically.
  Future<Map<String, dynamic>> _write({
    int? id,
    String? phone,
    required Map<String, Object?> body,
  }) async {
    checkCurrent();
    if (_contactWriters[_client] == true) {
      throw StateError('Contact update already pending');
    }
    _contactWriters[_client] = true;
    try {
      var minimumTime = 0;
      if (id != null) {
        final before = await _read(id);
        if (_inAddressBook(before)) return before;
        minimumTime = before['updateTime'] as int;
      }
      final Map reply;
      try {
        reply = await _request(id == null ? _create : _action, body);
      } on _RejectedContact {
        rethrow;
      } catch (_) {
        throw const ContactWriteUnconfirmed();
      }
      try {
        if (id == null && reply['new'] is! bool) throw _badContact;
        if (id == null || reply.containsKey('contact')) {
          final ack = _person(reply['contact']);
          _checkTarget(ack, id: id, phone: phone);
          id ??= ack['id'] as int;
          if ((ack['updateTime'] as int) < minimumTime) throw _badContact;
          minimumTime = ack['updateTime'] as int;
        }
        final saved = await _read(id, phone: phone);
        if (!_inAddressBook(saved) ||
            (saved['updateTime'] as int) < minimumTime) {
          throw _badContact;
        }
        // Creating a number already in MAX does not rename that contact.
        if (phone != null && reply['new'] == true) {
          final custom = (saved['names'] as List).where(
            (name) => name['type'] == 'CUSTOM',
          );
          if (custom.length != 1 ||
              custom.single['firstName'] != body['firstName'] ||
              (custom.single['lastName'] ?? '') != (body['lastName'] ?? '')) {
            throw _badContact;
          }
        }
        return {...saved, if (phone != null) 'phone': phone};
      } catch (_) {
        throw const ContactWriteUnconfirmed();
      }
    } finally {
      _contactWriters[_client] = null;
    }
  }
}

class _RejectedContact extends MaxError {
  _RejectedContact(MaxError reason) : super(reason.message);
}
