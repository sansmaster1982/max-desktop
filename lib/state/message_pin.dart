import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/max/models/chat_preview.dart' show isDarkText;
import '../data/max/models/forward_message.dart' show protectedForwardLabel;
import 'providers.dart';

final messagePinProvider = AsyncNotifierProvider.family<MessagePin, int?, int>(
  MessagePin.new,
);

/// A local bookmark. Never persist a preview, file name or message body.
class MessagePin extends FamilyAsyncNotifier<int?, int> {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  int? _owner;
  bool _saving = false;

  String _key(int owner) => 'maxim_message_pin_v1_${owner}_$arg';
  bool _current(int owner) =>
      _owner == owner && ref.read(maxClientProvider).myProfileId == owner;

  @override
  Future<int?> build(int chatId) async {
    final owner = _owner = ref.watch(maxClientProvider).myProfileId;
    ref.onDispose(() => _owner = null);
    if (owner == null || owner <= 0) return null;
    final saved = await _storage.read(key: _key(owner));
    final id = int.tryParse(saved ?? '');
    if (id == null || !_current(owner) || !await _ordinary(id)) return null;
    return _current(owner) ? id : null;
  }

  Future<bool> _ordinary(int id) async {
    if (id == 0) return false;
    final db = await ref.read(appDatabaseProvider.future);
    // An acknowledged upload can still have attachments keyed by local_id.
    final rows = await db.raw.rawQuery(
      '''
      SELECT m.text FROM messages m JOIN chats c ON c.id = m.chat_id
      WHERE m.chat_id = ? AND m.id = ? AND c.is_hidden = 0
        AND m.status IN ('sent', 'delivered', 'read') AND m.dm_binding IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM attachments a WHERE a.chat_id = m.chat_id
            AND (a.message_server_id = m.id OR a.message_local_id = m.local_id)
            AND (LOWER(a.file_name) LIKE '%.darkm' OR LOWER(a.local_path) LIKE '%.darkm')
        )
    ''',
      [arg, id],
    );
    if (rows.length != 1) return false;
    final text = rows.single['text'] as String;
    return !isDarkText(text) && text.trim() != protectedForwardLabel;
  }

  Future<bool> set(int? messageId) async {
    final owner = _owner;
    if (owner == null || owner <= 0 || _saving || !_current(owner)) {
      return false;
    }
    _saving = true;
    try {
      if (state.isLoading) await future;
      if (!_current(owner)) return false;
      if (messageId == null) {
        await _storage.delete(key: _key(owner));
      } else {
        if (!await _ordinary(messageId) || !_current(owner)) return false;
        await _storage.write(key: _key(owner), value: '$messageId');
      }
      if (!_current(owner)) return false;
      state = AsyncData(messageId);
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving = false;
    }
  }
}
