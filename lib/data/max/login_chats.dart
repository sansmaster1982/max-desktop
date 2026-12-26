import 'contact_name.dart';

/// Read only public display fields from the current account's LOGIN page.
/// Contacts never create chat rows or supply a route for an unknown peer.
List<dynamic> withDialogProfiles(List chats, Object? contacts, int owner) {
  if (contacts is! List || contacts.isEmpty || owner <= 0) return chats;
  final byId = <int, Map>{};
  for (final entry in contacts.whereType<Map>()) {
    final profile = entry['contact'] ?? entry;
    if (profile is! Map) continue;
    final id = profile['id'];
    if (id is int && id > 0 && id != owner) byId[id] = profile;
  }
  return chats
      .map((row) {
        if (row is! Map || (row['type'] ?? row['chatType']) != 'DIALOG') {
          return row;
        }
        final members = row['participants'];
        if (members is! Map || members.length != 2) return row;
        final ids = members.keys.map((k) => int.tryParse(k.toString())).toSet();
        if (!ids.remove(owner) || ids.length != 1) return row;
        final profile = byId[ids.single];
        if (profile == null) return row;
        final name = displayContactName(
          profile.map((k, v) => MapEntry(k.toString(), v)),
        );
        final image = displayAvatarUrl(profile);
        return {
          ...row,
          if (name != null && row['title'] == null && row['name'] == null)
            'title': name,
          if (image != null && displayAvatarUrl(row) == null)
            'avatarUrl': image,
        };
      })
      .toList(growable: false);
}
