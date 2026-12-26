import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';

/// Only requests accepted by MAX are logged. The recipient may never answer.
typedef OutgoingCall = ({int peerId, DateTime started, bool video});

final callHistoryProvider =
    AsyncNotifierProvider<CallHistory, List<OutgoingCall>>(CallHistory.new);

class CallHistory extends AsyncNotifier<List<OutgoingCall>> {
  static const limit = 100;

  @override
  Future<List<OutgoingCall>> build() async {
    // appDatabaseProvider is tied to a single verified account. Names and
    // avatars come from the current visible chats, never from this table.
    final db = await ref.watch(appDatabaseProvider.future);
    final rows = await db.raw.query(
      'outgoing_calls',
      orderBy: 'rowid DESC',
      limit: limit,
    );
    return [
      for (final row in rows)
        (
          peerId: row['peer_id'] as int,
          started: DateTime.fromMillisecondsSinceEpoch(
            row['started_ms'] as int,
          ),
          video: row['video'] == 1,
        ),
    ];
  }

  Future<void> record({required int peerId, required bool video}) async {
    final started = DateTime.now().millisecondsSinceEpoch;
    final db = await ref.read(appDatabaseProvider.future);
    await db.raw.transaction((txn) async {
      await txn.insert('outgoing_calls', {
        'peer_id': peerId,
        'started_ms': started,
        'video': video ? 1 : 0,
      });
      await txn.rawDelete(
        'DELETE FROM outgoing_calls WHERE rowid NOT IN '
        '(SELECT rowid FROM outgoing_calls ORDER BY rowid DESC LIMIT ?)',
        [limit],
      );
    });
    ref.invalidateSelf();
  }

  Future<void> clear() async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.raw.delete('outgoing_calls');
    ref.invalidateSelf();
  }
}
