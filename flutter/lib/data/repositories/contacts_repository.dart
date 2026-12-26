import 'dart:async';
import 'dart:math';

import 'package:flutter_contacts/flutter_contacts.dart';

import '../local/database.dart';
import '../max/contact_name.dart';
import '../max/max_client.dart';
import '../max/models/contact.dart';

export '../max/max_client.dart' show ContactWriteUnconfirmed, isPeopleQuery;

class ContactsRepository {
  ContactsRepository({required this.client, required this.db});

  final MaxClient client;
  final AppDatabase db;

  Future<List<MaxContact>> listLocal() => db.contacts();
  Future<MaxContact?> get(int id) => db.contact(id);

  /// A separate, explicit search. Results are not address-book entries.
  Future<List<MaxContact>> searchPeople(String query) async {
    if (!isPeopleQuery(query)) throw const FormatException('Invalid name');
    return client.contactDirectory.searchPeople(query);
  }

  Future<MaxContact> createContact({
    required String phone,
    required String firstName,
    String lastName = '',
  }) async {
    final directory = client.contactDirectory;
    final raw = await directory.createContact(
      phone: phone,
      firstName: firstName,
      lastName: lastName,
    );
    return _remember(
      raw,
      checkCurrent: directory.checkCurrent,
      savedInMax: true,
    );
  }

  Future<MaxContact> addContact(int contactId) async {
    final directory = client.contactDirectory;
    final raw = await directory.addContact(contactId);
    return _remember(
      raw,
      checkCurrent: directory.checkCurrent,
      savedInMax: true,
    );
  }

  /// Найти контакт по телефону, сохранить локально, вернуть.
  /// Бросает [StateError] если сервер ничего не нашёл.
  Future<MaxContact> findByPhone(String phone) async {
    final normalized = contactPhone(phone);
    if (normalized == null) throw const FormatException('Invalid phone');
    final session = client.callSession;
    if (session == null) throw StateError('Contact session unavailable');
    final raw = await client.findContactByPhone(normalized);
    final id = raw['id'];
    if (id is! int ||
        id <= 0 ||
        (raw['phone'] != null &&
            !matchesContactPhone(raw['phone'], normalized))) {
      throw StateError('Контакт с таким номером не найден');
    }
    return _remember(
      {...raw, 'phone': normalized},
      savedInMax: raw['savedInMax'] == true,
      checkCurrent: () {
        if (!identical(client.callSession, session)) {
          throw StateError('Contact session changed');
        }
      },
    );
  }

  Future<MaxContact> _remember(
    Map<String, dynamic> raw, {
    required void Function() checkCurrent,
    required bool savedInMax,
  }) async {
    final id = raw['id'] as int;
    checkCurrent();
    final existing = await db.contact(id);
    checkCurrent();
    final clearAvatar = isAvatarRemoved(raw);
    final profile = LoginContacts.readProfile(id, raw);
    final c = MaxContact(
      id: id,
      name: profile?.name ?? existing?.name,
      phone: profile?.phone ?? existing?.phone,
      avatarUrl:
          clearAvatar ? null : displayAvatarUrl(raw) ?? existing?.avatarUrl,
      aliases:
          raw['aliases'] is List<String>
              ? raw['aliases'] as List<String>
              : profile?.aliases ?? const [],
      savedInMax: savedInMax,
    );
    await db.upsertContact(c, clearAvatar: clearAvatar);
    checkCurrent();
    if (c.savedInMax) client.loginContacts.remember(c);
    return c;
  }

  Future<void> refresh(List<int> ids) async {
    if (ids.isEmpty) return;
    final info = await client.contactInfo(ids);
    final arr = info['contacts'] ?? info['items'] ?? info['contactList'];
    if (arr is! List) return;
    final requested = ids.toSet();
    for (final m in arr) {
      if (m is! Map) continue;
      final record = m.containsKey('contact') ? m['contact'] : m;
      if (record is! Map) continue;
      final id = record['id'];
      if (id is! int || id <= 0 || !requested.contains(id)) continue;
      final mm = record.map((k, v) => MapEntry(k.toString(), v));
      final phone = mm['phone'];
      await db.upsertContact(
        MaxContact(
          id: id,
          name: displayContactName(mm),
          phone: phone is String || phone is int ? phone.toString() : null,
          avatarUrl: displayAvatarUrl(mm),
        ),
        clearAvatar: isAvatarRemoved(mm),
      );
    }
  }

  Future<void> remove(int contactId) async {
    await db.deleteContact(contactId);
  }

  Future<List<MaxContact>> search(String query) async {
    return filterContacts(await db.contacts(), query);
  }

  /// Жёсткий потолок на число резолвов номеров за один импорт. Массовое
  /// перечисление справочника через op=46 — главный поведенческий бан-сигнал
  /// (по данным антифрода MAX спам/скрейпинг — причина №1 блокировок). Так
  /// что импорт намеренно «человеческий»: мало и медленно.
  static const int bulkLookupCap = 50;

  /// Bulk-поиск контактов по списку номеров. Anti-ban профиль: строго
  /// последовательно (не пачками), по одному запросу раз в ~1.1–1.8с с
  /// джиттером, не более [bulkLookupCap] номеров за раз. Возвращает
  /// (найдено, проверено, пропущено-сверх-лимита).
  Future<({int found, int checked, int skipped})> bulkLookupByPhones(
    List<String> phones, {
    void Function(int done, int total)? onProgress,
  }) async {
    final cleaned = <String>{};
    for (final p in phones) {
      final n = _normalizePhone(p);
      if (n != null) cleaned.add(n);
    }
    final all = cleaned.toList();
    final list =
        all.length > bulkLookupCap ? all.sublist(0, bulkLookupCap) : all;
    final skipped = all.length - list.length;
    final total = list.length;
    var done = 0;
    var found = 0;
    final rng = Random();
    onProgress?.call(done, total);

    for (final phone in list) {
      if (client.token == null) break;
      if (await _lookupOne(phone)) found++;
      done++;
      onProgress?.call(done, total);
      if (done < total) {
        // 1.1–1.8с между запросами: темп живого человека, не сканера.
        final ms = 1100 + rng.nextInt(700);
        await Future<void>.delayed(Duration(milliseconds: ms));
      }
    }
    return (found: found, checked: total, skipped: skipped);
  }

  Future<bool> _lookupOne(String phone) async {
    try {
      await findByPhone(phone);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Запросить разрешение, прочитать адресную книгу, найти в MAX
  /// тех, кто там зарегистрирован. Возвращает (найдено, проверено, пропущено).
  Future<({int found, int checked, int skipped})> importFromAddressBook({
    void Function(int done, int total)? onProgress,
  }) async {
    final granted = await FlutterContacts.requestPermission(readonly: true);
    if (!granted) {
      throw StateError('Нет разрешения на чтение контактов');
    }
    final contacts = await FlutterContacts.getContacts(withProperties: true);
    final phones = <String>{};
    for (final c in contacts) {
      for (final ph in c.phones) {
        final n = _normalizePhone(ph.number);
        if (n != null) phones.add(n);
      }
    }
    if (phones.isEmpty) {
      onProgress?.call(0, 0);
      return (found: 0, checked: 0, skipped: 0);
    }
    return bulkLookupByPhones(phones.toList(), onProgress: onProgress);
  }

  /// Оставить только цифры; если был ведущий `+`, сохранить его.
  static String? _normalizePhone(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final hasPlus = trimmed.startsWith('+');
    final digits = trimmed.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return null;
    return hasPlus ? '+$digits' : digits;
  }
}
