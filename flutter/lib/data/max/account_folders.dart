part of 'max_client.dart';

/// Mirrors the desktop client's FOLDERS_LIST and FOLDER_DETAILS reads.
/// Neither this adapter nor its UI can write folders to the account.
extension AccountFoldersClient on MaxClient {
  AccountFolderReader get folderReader => AccountFolderReader(
    this,
    (session, opcode, payload) => _request(opcode, payload, forCall: session),
  );
}

const _invalidFolderReply = FormatException('Invalid folder snapshot');

class AccountFolder {
  AccountFolder._(Map row)
    : id = _id(row['id']),
      title = _title(row['title']),
      include = _codes(row, 'include'),
      favorites = _codes(row, 'favorites'),
      filters = _codes(row, 'filters'),
      options = _codes(row, 'options'),
      hasUnsupportedExclusions =
          _hasExclusions(row, 'exclude') ||
          _hasExclusions(row, 'allFilterExcludeFolders') {
    if (row.containsKey('updateTime') && row['updateTime'] is! int) {
      throw _invalidFolderReply;
    }
  }

  final String id;
  final String title;
  final List<int> include, favorites, filters, options;
  final bool hasUnsupportedExclusions;

  static bool _hasExclusions(Map row, String key) {
    if (!row.containsKey(key)) return false;
    final value = row[key];
    return value is! List || value.isNotEmpty;
  }

  static String _id(Object? value) {
    if (value is! String || value.isEmpty || value.length > 256) {
      throw _invalidFolderReply;
    }
    return value;
  }

  static String _title(Object? value) {
    if (value is! String || value.length > 256) throw _invalidFolderReply;
    return value.trim();
  }

  static List<int> _codes(Map row, String key) {
    if (!row.containsKey(key)) return const [];
    final values = row[key];
    if (values is! List ||
        values.length > 1000 ||
        values.any((id) => id is! int) ||
        values.toSet().length != values.length) {
      throw _invalidFolderReply;
    }
    return List<int>.unmodifiable(values);
  }
}

class AccountFolderReader {
  AccountFolderReader(this.client, this._send);
  final MaxClient client;
  final Future<MaxFrame> Function(
    Object session,
    int opcode,
    Map<String, Object?> payload,
  )
  _send;

  Future<({int sync, List<AccountFolder> folders})> read(Object session) async {
    Future<Map> request(int opcode, Map<String, Object?> payload) async {
      if (!identical(client.callSession, session)) throw _invalidFolderReply;
      final reply = await _send(session, opcode, payload);
      final data = reply.decoded;
      if (!identical(client.callSession, session) ||
          reply.cmd != 1 ||
          reply.opcode != opcode ||
          data is! Map ||
          data['error'] != null ||
          data['errorCode'] != null ||
          data['ok'] == false ||
          data['success'] == false) {
        throw _invalidFolderReply;
      }
      return data;
    }

    final summary = await request(272, const {});
    final raw = summary['foldersOrder'];
    final sync = summary['folderSync'];
    // A delta or a partial reply is never an instruction to clear the cache.
    if (sync is! int || raw is! List || raw.length > 1000) {
      throw _invalidFolderReply;
    }
    final order = raw.map(AccountFolder._id).toList();
    final pending = order.toSet();
    if (order.length != pending.length) throw _invalidFolderReply;
    final byId = <String, AccountFolder>{};
    void take(Object? records) {
      if (records is! List || records.length > pending.length) {
        throw _invalidFolderReply;
      }
      for (final entry in records) {
        if (entry is! Map) throw _invalidFolderReply;
        final folder = AccountFolder._(entry);
        if (!pending.remove(folder.id)) throw _invalidFolderReply;
        byId[folder.id] = folder;
      }
    }

    if (summary.containsKey('folders')) take(summary['folders']);
    if (pending.isNotEmpty) {
      final details = await request(273, {'folderIds': pending.toList()});
      take(details['folders']);
    }
    if (pending.isNotEmpty) throw _invalidFolderReply;
    return (sync: sync, folders: [for (final id in order) byId[id]!]);
  }
}
