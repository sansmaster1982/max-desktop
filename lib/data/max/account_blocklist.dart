part of 'max_client.dart';

/// A contact from the account's filtered list, never from an inferred chat flag.
class BlockedContact {
  const BlockedContact._(this.id, this.name, this.updated, this.blocked);

  final int id;
  final String name;
  final int updated;
  final bool blocked;

  static BlockedContact _parse(Object? raw, {bool filtered = false}) {
    if (raw is! Map) throw _badBlockReply;
    final id = raw['id'];
    final update = raw['updateTime'];
    final names = raw['names'];
    // The filtered endpoint can omit status. An explicit contradictory
    // status or a malformed DTO invalidates the page, including its count.
    if (id is! int ||
        id <= 0 ||
        update is! int ||
        names is! List ||
        (raw.containsKey('status') &&
            (filtered
                ? raw['status'] != 'BLOCKED'
                : !const {
                  'BLOCKED',
                  'REMOVED',
                  'HIDDEN',
                }.contains(raw['status'])))) {
      throw _badBlockReply;
    }
    for (final entry in names) {
      if (entry is! Map ||
          (entry.containsKey('type') &&
              !const {'ONEME', 'CUSTOM'}.contains(entry['type'])) ||
          const ['name', 'firstName', 'lastName'].any(
            (field) => entry.containsKey(field) && entry[field] is! String,
          )) {
        throw _badBlockReply;
      }
    }
    final name = displayContactName({'names': names, 'flags': raw['flags']});
    return BlockedContact._(
      id,
      name ?? uiText("Пользователь {0}", [id]),
      update,
      filtered || raw['status'] == 'BLOCKED',
    );
  }
}

MaxError get _badBlockReply =>
    MaxError(uiText("MAX не подтвердил данные чёрного списка"));
MaxNotConnected get _lostBlockSession =>
    MaxNotConnected(uiText("Сеанс изменился"));
final _blockWrites = Expando<bool>();

/// Bind even a delayed write to the exact login, as for calls. No retries,
/// no local flag that could be mistaken for account-wide blocking.
extension AccountBlocklistClient on MaxClient {
  AccountBlocklist get blocklist => AccountBlocklist(
    this,
    (session, opcode, payload) => _request(opcode, payload, forCall: session),
  );
}

class AccountBlocklist {
  AccountBlocklist(this.client, this._send);
  final MaxClient client;
  final Future<MaxFrame> Function(
    Object session,
    int opcode,
    Map<String, Object?> payload,
  )
  _send;

  static const pageSize = 100;
  static const _contactsList = 36;
  static const _contactAction = 34;

  Future<Map> _blockRequest(
    Object session,
    int opcode,
    Map<String, Object?> payload,
  ) async {
    if (!identical(session, client.callSession)) throw _lostBlockSession;
    final reply = await _send(session, opcode, payload);
    if (!identical(session, client.callSession)) throw _lostBlockSession;
    final data = reply.decoded;
    if (reply.cmd != 1 ||
        reply.opcode != opcode ||
        data is! Map ||
        data['error'] != null ||
        data['errorCode'] != null ||
        data['ok'] == false ||
        data['success'] == false) {
      throw _badBlockReply;
    }
    return data;
  }

  Future<List<BlockedContact>> listBlockedContacts(Object session) async {
    final reply = await _blockRequest(session, _contactsList, const {
      'status': 'BLOCKED',
      'from': 0,
      'count': pageSize,
    });
    final rows = reply['contacts'];
    if (rows is! List || rows.length > pageSize) throw _badBlockReply;
    final seen = <int>{};
    return List.unmodifiable(
      rows.map((raw) {
        final item = BlockedContact._parse(raw, filtered: true);
        if (item.id == client.myProfileId || !seen.add(item.id)) {
          throw _badBlockReply;
        }
        return item;
      }),
    );
  }

  Future<BlockedContact> _blockStatus(Object session, int id) async {
    final reply = await _blockRequest(session, MaxOp.contactInfo, {
      'contactIds': [id],
    });
    final rows = reply['contacts'];
    if (rows is! List || rows.length != 1) throw _badBlockReply;
    final item = BlockedContact._parse(rows.single);
    if (item.id != id) throw _badBlockReply;
    return item;
  }

  /// The caller has confirmed a specific action and target. An empty ACK is
  /// not enough. Re-read the contact and the list on this same connection.
  Future<List<BlockedContact>> setContactBlocked(
    Object session,
    int id, {
    required bool blocked,
  }) async {
    if (id <= 0 ||
        client.myProfileId == null ||
        id == client.myProfileId ||
        _blockWrites[client] == true) {
      throw _badBlockReply;
    }
    _blockWrites[client] = true;
    try {
      final before = await _blockStatus(session, id);
      var minimumTime = before.updated;
      if (before.blocked != blocked) {
        final reply = await _blockRequest(session, _contactAction, {
          'contactId': id,
          'action': blocked ? 'BLOCK' : 'UNBLOCK',
        });
        if (reply.containsKey('contact')) {
          final contact = BlockedContact._parse(reply['contact']);
          if (contact.id != id || contact.updated < before.updated) {
            throw _badBlockReply;
          }
          minimumTime = contact.updated;
        }
        final after = await _blockStatus(session, id);
        if (after.updated < minimumTime || after.blocked != blocked) {
          throw _badBlockReply;
        }
      }
      final refreshed = await listBlockedContacts(session);
      if (refreshed.any((entry) => entry.id == id) != blocked &&
          (!blocked || refreshed.length < pageSize)) {
        throw _badBlockReply;
      }
      return refreshed;
    } finally {
      _blockWrites[client] = null;
    }
  }
}
