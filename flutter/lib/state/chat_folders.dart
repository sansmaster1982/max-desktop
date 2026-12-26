import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../data/max/max_client.dart';
import '../data/max/models/chat.dart';
import 'providers.dart';

enum FolderFilter {
  personal(4),
  group(3),
  channel(2),
  unread(0),
  read(1),
  muted(7),
  audible(11),
  pinned(null);

  const FolderFilter(this.serverCode);
  final int? serverCode;

  FolderFilter? get opposite => switch (this) {
    unread => read,
    read => unread,
    muted => audible,
    audible => muted,
    _ => null,
  };

  bool matches(MaxChat c) => switch (this) {
    personal => !c.isGroup && !c.isChannel && c.isDialog,
    group => c.isGroup && !c.isChannel,
    channel => c.isChannel,
    unread => c.unreadCount > 0,
    read => c.unreadCount == 0,
    muted => c.isMuted,
    audible => !c.isMuted,
    pinned => c.isPinned,
  };
}

class ChatFolder {
  const ChatFolder({
    required this.id,
    required this.name,
    required this.chatIds,
    this.filters = const {},
    this.excluded = const {},
    this.fromMax = false,
    this.favorites = const [],
    this.hideIfEmpty = false,
  });

  final String id;
  final String name;
  final Set<int> chatIds;
  final Set<FolderFilter> filters;
  final Set<int> excluded;
  final bool fromMax;
  final List<int> favorites;
  final bool hideIfEmpty;

  static bool automatic(Set<FolderFilter> filters, MaxChat c) {
    if (filters.isEmpty || c.isEmptyDialog) return false;
    bool hasType = false;
    bool matchesType = false;
    for (final rule in filters) {
      if (rule == FolderFilter.personal ||
          rule == FolderFilter.group ||
          rule == FolderFilter.channel) {
        hasType = true;
        if (rule.matches(c)) matchesType = true;
      } else if (!rule.matches(c)) {
        return false;
      }
    }
    return !hasType || matchesType;
  }

  bool contains(MaxChat chat) {
    if (chat.isHidden || chat.isArchived) return false;
    final id = fromMax ? chat.serverChatId : chat.id;
    return id != null &&
        !excluded.contains(id) &&
        (chatIds.contains(id) || automatic(filters, chat));
  }

  void orderFavorites(List<MaxChat> shown) {
    if (!fromMax || favorites.isEmpty) return;
    final preferred = favorites.toSet();
    final map = <int, MaxChat>{};
    shown.removeWhere((chat) {
      if (!preferred.contains(chat.serverChatId)) return false;
      map[chat.serverChatId!] = chat;
      return true;
    });
    shown.insertAll(0, favorites.map((id) => map[id]).whereType<MaxChat>());
  }

  static ChatFolder? fromAccount(AccountFolder data) {
    if (data.title.isEmpty ||
        data.hasUnsupportedExclusions ||
        data.options.any((v) => v < 0 || v > 4)) {
      return null;
    }
    final filters = <FolderFilter>{};
    for (final code in data.filters) {
      final rule =
          FolderFilter.values.where((f) => f.serverCode == code).firstOrNull;
      // Dropping just one unknown condition could expose unrelated chats.
      if (rule == null) return null;
      filters.add(rule);
    }
    return ChatFolder(
      id: 'max/${data.id}',
      name: data.title,
      fromMax: true,
      favorites: data.favorites,
      hideIfEmpty: data.options.contains(0),
      chatIds: Set.unmodifiable({...data.include, ...data.favorites}),
      filters: Set.unmodifiable(filters),
    );
  }

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'chatIds': chatIds.toList(),
    if (filters.isNotEmpty) 'filters': filters.map((f) => f.name).toList(),
    if (excluded.isNotEmpty) 'excluded': excluded.toList(),
    if (favorites.isNotEmpty) 'favorites': favorites,
    if (hideIfEmpty) 'hideIfEmpty': true,
  };

  factory ChatFolder.fromJson(
    Map<String, dynamic> data, {
    bool fromMax = false,
  }) {
    final id = data['id'];
    final name = data['name'];
    final ids = data['chatIds'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        ids is! List ||
        ids.any((v) => v is! int)) {
      throw const FormatException('Неверная запись папки');
    }
    return ChatFolder(
      id: id,
      name: name.trim(),
      chatIds: Set<int>.unmodifiable(ids.cast<int>()),
      fromMax: fromMax,
      hideIfEmpty: fromMax && data['hideIfEmpty'] == true,
      filters: Set.unmodifiable(
        ((data['filters'] ?? const []) as List).cast<String>().map(
          FolderFilter.values.byName,
        ),
      ),
      excluded: Set.unmodifiable(
        ((data['excluded'] ?? const []) as List).cast<int>(),
      ),
      favorites: List.unmodifiable(
        ((data['favorites'] ?? const []) as List).cast<int>(),
      ),
    );
  }
}

final folderStoreProvider =
    AsyncNotifierProvider<FolderStore, List<ChatFolder>>(FolderStore.new);

final folderReaderProvider = Provider<AccountFolderReader>(
  (ref) => ref.watch(maxClientProvider).folderReader,
);

/// Список чатов доступен, пока загружаются настройки папок.
final chatFoldersProvider = Provider<List<ChatFolder>>((ref) {
  return ref.watch(folderStoreProvider).asData?.value ?? const [];
});

class FolderStore extends AsyncNotifier<List<ChatFolder>> {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static String _key(int owner) => 'maxim_chat_folders_v1_$owner';
  static String _maxKey(int owner) => 'maxim_chat_folders_cloud_v1_$owner';

  int? _owner;
  int? _folderSync;
  bool _saving = false;

  @override
  Future<List<ChatFolder>> build() async {
    final client = ref.watch(maxClientProvider);
    final owner = _owner = client.myProfileId;
    _folderSync = null;
    ref.onDispose(() => _owner = null);
    if (owner == null || owner <= 0) return const [];
    final saved = await _storage.read(key: _key(owner));
    if (owner != _owner || owner != client.myProfileId) {
      return const [];
    }
    final local = [
      for (final row in jsonDecode(saved ?? '[]') as List)
        ChatFolder.fromJson(row as Map<String, dynamic>),
    ];
    // Server copies can be fetched again and must never hide local folders.
    List<ChatFolder> copies = const [];
    try {
      final cloud = await _storage.read(key: _maxKey(owner));
      if (cloud != null && _owner == owner && client.myProfileId == owner) {
        final snapshot = jsonDecode(cloud) as Map;
        copies = [
          for (final row in snapshot['folders'] as List)
            ChatFolder.fromJson(row as Map<String, dynamic>, fromMax: true),
        ];
        _folderSync = snapshot['sync'] as int;
      }
    } catch (_) {
      // Leave the cache alone until a successful manual refresh.
    }
    if (_owner != owner || client.myProfileId != owner) return const [];
    return List.unmodifiable([...local, ...copies]);
  }

  /// A manual pull updates read-only copies only. Returns the skipped count.
  Future<int> refreshFromMax() async {
    final owner = _owner;
    final client = ref.read(maxClientProvider);
    final session = client.callSession;
    bool active() =>
        owner != null &&
        owner == _owner &&
        owner == client.myProfileId &&
        identical(session, client.callSession);
    if (_saving || owner == null || session == null || !active()) {
      throw StateError(uiText('Папки недоступны'));
    }
    final current = state.requireValue;
    final reader = ref.read(folderReaderProvider);
    _saving = true;
    try {
      final snapshot = await reader.read(session);
      if (!active()) throw StateError(uiText('Аккаунт изменился'));
      if (_folderSync != null && snapshot.sync < _folderSync!) {
        throw const FormatException('Stale folder snapshot');
      }
      final copies = <ChatFolder>[];
      int skipped = 0;
      for (final row in snapshot.folders) {
        if (row.id == 'all.chat.folder' || row.id == 'chat.channel.folder') {
          continue;
        }
        final folder = ChatFolder.fromAccount(row);
        if (folder == null) {
          skipped++;
        } else {
          copies.add(folder);
        }
      }
      await _storage.write(
        key: _maxKey(owner),
        value: jsonEncode({'sync': snapshot.sync, 'folders': copies}),
      );
      if (!active()) throw StateError(uiText('Аккаунт изменился'));
      _folderSync = snapshot.sync;
      state = AsyncData(
        List.unmodifiable([...current.where((f) => !f.fromMax), ...copies]),
      );
      return skipped;
    } finally {
      _saving = false;
    }
  }

  Future<void> save({
    String? id,
    required String name,
    required Set<int> chatIds,
    Set<FolderFilter> filters = const {},
    Set<int> excluded = const {},
  }) async {
    final title = name.trim();
    if (title.isEmpty) throw FormatException(uiText("Введите название папки"));
    final current = state.requireValue.where((f) => !f.fromMax);
    if (current.any(
      (f) => f.id != id && f.name.toLowerCase() == title.toLowerCase(),
    )) {
      throw FormatException(uiText("Папка с таким названием уже есть"));
    }
    final folder = ChatFolder(
      id: id ?? const Uuid().v4(),
      name: title,
      chatIds: Set<int>.unmodifiable(chatIds),
      filters: Set.unmodifiable(filters),
      excluded: Set.unmodifiable(excluded.difference(chatIds)),
    );
    if (id != null && !current.any((f) => f.id == id)) {
      throw StateError(uiText("Папка удалена"));
    }
    await _commit([
      for (final item in current) item.id == id ? folder : item,
      if (id == null) folder,
    ]);
  }

  Future<void> remove(String id) => _commit([
    for (final folder in state.requireValue)
      if (!folder.fromMax && folder.id != id) folder,
  ]);

  Future<void> _commit(List<ChatFolder> next) async {
    final owner = _owner;
    if (_saving ||
        owner == null ||
        owner <= 0 ||
        ref.read(maxClientProvider).myProfileId != owner) {
      throw StateError(uiText("Папки недоступны"));
    }
    _saving = true;
    try {
      await _storage.write(key: _key(owner), value: jsonEncode(next));
      if (_owner != owner || ref.read(maxClientProvider).myProfileId != owner) {
        return;
      }
      state = AsyncData(
        List<ChatFolder>.unmodifiable([
          ...next,
          ...state.requireValue.where((f) => f.fromMax),
        ]),
      );
    } finally {
      _saving = false;
    }
  }
}
