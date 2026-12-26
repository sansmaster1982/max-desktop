/// Untrusted names must never supply a path, alternate data stream, reserved
/// Windows device name, or a bidirectional override hiding the extension.
String attachmentName(String? name) {
  var safe = (name ?? '')
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(
        RegExp(r'[\x00-\x1f\x7f<>:"|?*\u202a-\u202e\u2066-\u2069]'),
        '_',
      )
      .trim()
      .replaceFirst(RegExp(r'[ .]+$'), '');
  if (safe.isEmpty) return 'file';
  final reserved = RegExp(
    r'^(con|prn|aux|nul|conin\$|conout\$|com[1-9¹²³]|lpt[1-9¹²³])$',
    caseSensitive: false,
  );
  if (reserved.hasMatch(safe.split('.').first.trimRight())) safe = '_$safe';
  // Leave room for the cache directory and file id. Keep suffixes, including
  // .darkm, and avoid splitting a UTF-16 surrogate pair.
  if (safe.length > 100) {
    final dot = safe.lastIndexOf('.');
    final suffix =
        dot > 0 && safe.length - dot <= 16 ? safe.substring(dot) : '';
    var end = 100 - suffix.length;
    if ((safe.codeUnitAt(end - 1) & 0xfc00) == 0xd800) end--;
    safe = safe.substring(0, end).replaceFirst(RegExp(r'[ .]+$'), '') + suffix;
  }
  return safe;
}
