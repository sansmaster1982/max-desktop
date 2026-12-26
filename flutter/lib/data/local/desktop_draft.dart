part of 'secure_storage.dart';

/// Ordinary text only. A confirmed dialog (including aliases) has the same
/// owner and scope as its protection policy, but uses a separate storage key.
class DesktopDraft {
  DesktopDraft() : _store = null, _binding = '', _owner = 0;

  DesktopDraft._(this._store, this._binding, this._owner);

  static const _prefix = 'maxim_desktop_draft_key_v1_';
  static final _cipher = AesGcm.with256bits();
  final SecureStorage? _store;
  final String _binding;
  final int _owner;
  String _text = '';
  bool _readable = true;
  bool _retired = false;
  int _revision = 0;

  static Future<Directory> _folder(SecureStorage store, int owner) async =>
      Directory(
        p.join((await store._draftDirectory()).path, 'drafts-v1-$owner'),
      );

  Future<File> _file() async =>
      File(p.join((await _folder(_store!, _owner)).path, '$_binding.draft'));

  // On Windows, the secure storage plugin rewrites its whole credential file
  // on every write. Keep only a single random key per profile there.
  Future<SecretKey> _secret({required bool create}) async {
    final name = '$_prefix$_owner';
    final encoded = await _store!._backend.read(key: name);
    if (encoded != null) return SecretKey(base64Decode(encoded));
    if (!create) throw StateError('Missing draft key');
    final key = await _cipher.newSecretKey();
    await _store._backend.write(
      key: name,
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  Future<void> _remove() async {
    final file = await _file();
    final temp = File('${file.path}.tmp');
    if (await temp.exists()) await temp.delete();
    if (await file.exists()) await file.delete();
  }

  static Future<void> _wipe(SecureStorage store, int owner) async {
    await store._delete('$_prefix$owner');
    final folder = await _folder(store, owner);
    if (!await folder.exists()) return;
    await for (final file in folder.list(followLinks: false)) {
      if (file is File &&
          (file.path.endsWith('.draft') || file.path.endsWith('.draft.tmp'))) {
        await file.delete();
      }
    }
  }

  Future<void> _write(String value) async {
    if (value.isEmpty) return _remove();
    final box = await _cipher.encrypt(
      utf8.encode(value),
      secretKey: await _secret(create: true),
      aad: utf8.encode(_binding),
    );
    final file = await _file();
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(box.concatenation(), flush: true);
    await temp.rename(file.path);
  }

  Future<void> _read() async {
    final file = await _file();
    if (!await file.exists()) return;
    final box = SecretBox.fromConcatenation(
      await file.readAsBytes(),
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    final bytes = await _cipher.decrypt(
      box,
      secretKey: await _secret(create: false),
      aad: utf8.encode(_binding),
    );
    _text = utf8.decode(bytes);
  }

  static Future<DesktopDraft> open(SecureStorage store, String binding) async {
    var draft = DesktopDraft();
    try {
      // A preceding editor may still be saving, or logout may be in flight.
      await store._change(() async {
        final owner = await store.readMyUserId();
        if (owner == null ||
            owner <= 0 ||
            !RegExp(
              '^maxim_dm_v1_${owner}_(chat|peer)_-?[0-9]+\$',
            ).hasMatch(binding) ||
            await store.darkRequired(binding)) {
          return;
        }
        draft = DesktopDraft._(store, binding, owner);
        await draft._read();
      });
    } catch (_) {
      // Keep typing possible without overwriting an unreadable draft.
      draft._readable = false;
    }
    return draft;
  }

  String get text => _text;
  Future<void> get settled => _store?._writes ?? Future.value();

  set text(String value) {
    if (_retired || value == _text) return;
    _text = value;
    final store = _store;
    if (store == null || !_readable) return;
    final revision = ++_revision;
    // Start immediately so closing a window doesn't lose a debounce timer.
    // Coalesce superseded edits and serialize the last one with sign-out.
    store._change(() async {
      if (_retired || _revision != revision) return;
      if (await store.readMyUserId() != _owner ||
          await store.darkRequired(_binding)) {
        return;
      }
      if (_retired || _revision != revision) return;
      await _write(value);
    }).ignore();
  }

  /// Stop the current editor before enabling protection. A late send or
  /// controller callback from that editor must never resurrect its text.
  Future<void> discard() async {
    _retired = true;
    _text = '';
    final store = _store;
    if (store != null) {
      await store._change(_remove);
    }
  }
}
