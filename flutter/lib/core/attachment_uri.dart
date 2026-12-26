/// Only HTTPS endpoints used by the MAX media service. Signed query strings
/// must stay out of logs and must not be forwarded on redirects.
Uri? trustedAttachmentUri(Object? value) {
  if (value is! String ||
      value.length > 8192 ||
      RegExp(r'[\x00-\x20\x7f\\#]').hasMatch(value)) {
    return null;
  }
  final authority = RegExp(
    r'^https://([^/?]+)',
    caseSensitive: false,
  ).firstMatch(value)?.group(1);
  if (authority == null || authority.contains('@') || authority.contains('%')) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.host.length > 253) {
    return null;
  }
  final host = uri.host;
  if (authority.toLowerCase() != host &&
      authority.toLowerCase() != '$host:443') {
    return null;
  }
  final label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  if (!host.split('.').every(label.hasMatch)) return null;
  const origins = ['oneme.ru', 'max.ru', 'okcdn.ru'];
  return origins.any((domain) => host == domain || host.endsWith('.$domain'))
      ? uri
      : null;
}
