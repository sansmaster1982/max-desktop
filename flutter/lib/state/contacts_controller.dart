import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/max/max_client.dart';
import '../data/max/models/contact.dart';
import '../data/repositories/contacts_repository.dart';
import 'providers.dart';

/// Прогресс импорта адресной книги. [total] = 0 означает «не запущено».
class ImportProgress {
  const ImportProgress({
    required this.done,
    required this.total,
    this.running = false,
    this.found,
    this.error,
  });

  final int done;
  final int total;
  final bool running;
  final int? found;
  final String? error;

  static const idle = ImportProgress(done: 0, total: 0);

  ImportProgress copyWith({
    int? done,
    int? total,
    bool? running,
    int? found,
    String? error,
  }) {
    return ImportProgress(
      done: done ?? this.done,
      total: total ?? this.total,
      running: running ?? this.running,
      found: found ?? this.found,
      error: error ?? this.error,
    );
  }
}

class ContactsListController extends AsyncNotifier<List<MaxContact>> {
  late Future<ContactsRepository> _repository;
  LoginContacts? _directory;
  List<MaxContact> _local = const [];
  int _revision = 0;

  @override
  Future<List<MaxContact>> build() async {
    final revision = ++_revision;
    StreamSubscription<void>? subscription;
    ref.onDispose(() {
      ++_revision;
      _directory = null;
      _local = const [];
      subscription?.cancel();
    });
    _repository = ref.watch(contactsRepositoryProvider.future);
    final repo = await _repository;
    if (revision != _revision) return const [];
    final directory = _directory = repo.client.loginContacts;
    final local = await repo.listLocal();
    if (!identical(directory, _directory) || directory.closed) return const [];
    if (revision == _revision) _local = local;
    // LOGIN may have completed before the first visit to Contacts. Read the
    // latest page after subscribing, then refresh on every reconnect.
    subscription = directory.changes.listen((_) {
      if (!identical(directory, _directory)) return;
      if (directory.closed) _local = const [];
      state = AsyncData(directory.merge(_local));
    });
    return directory.merge(_local);
  }

  Future<void> refresh() async {
    final directory = _directory;
    if (directory == null || directory.closed) return;
    final revision = ++_revision;
    try {
      final repo = await _repository;
      final local = await repo.listLocal();
      if (revision != _revision || directory.closed) return;
      _local = local;
      state = AsyncData(directory.merge(_local));
    } catch (e, st) {
      if (revision == _revision && !directory.closed) state = AsyncError(e, st);
    }
  }

  Future<void> removeContact(int id) async {
    final directory = _directory;
    if (directory == null || directory.closed) return;
    final repo = await _repository;
    await repo.remove(id);
    if (!identical(directory, _directory) || directory.closed) return;
    ++_revision;
    directory.hideLocally(id);
    _local = _local.where((c) => c.id != id).toList();
    state = AsyncData(directory.merge(_local));
  }

  /// Возвращает (найдено, проверено, пропущено-сверх-лимита). Прогресс
  /// пробрасывается callback'ом, итог — через возвращаемое значение.
  Future<({int found, int checked, int skipped})> importFromAddressBook({
    void Function(ImportProgress progress)? onProgress,
  }) async {
    final directory = _directory;
    final repo = await _repository;
    if (directory == null ||
        directory.closed ||
        !identical(directory, _directory)) {
      throw StateError('Сеанс изменился');
    }
    onProgress?.call(ImportProgress.idle.copyWith(running: true));
    try {
      final result = await repo.importFromAddressBook(
        onProgress: (done, total) {
          onProgress?.call(
            ImportProgress(done: done, total: total, running: true),
          );
        },
      );
      if (identical(directory, _directory)) await refresh();
      onProgress?.call(
        ImportProgress(done: 0, total: 0, running: false, found: result.found),
      );
      return result;
    } catch (e) {
      onProgress?.call(
        ImportProgress(done: 0, total: 0, running: false, error: e.toString()),
      );
      rethrow;
    }
  }
}

final contactsListProvider =
    AsyncNotifierProvider<ContactsListController, List<MaxContact>>(
      ContactsListController.new,
    );
