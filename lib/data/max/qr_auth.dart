import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/errors.dart';

MaxLoginFailed get _invalid =>
    MaxLoginFailed(uiText("MAX не подтвердил данные входа по QR-коду."));

String _value(Object? value, {int limit = 4096}) {
  if (value is! String ||
      value.isEmpty ||
      value.length > limit ||
      RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(value)) {
    throw _invalid;
  }
  return value;
}

num _number(Object? value) {
  if (value is! num || !value.isFinite || value < 0) throw _invalid;
  return value;
}

Duration _ttl(Object? value) {
  final ms = _number(value);
  if (ms > 0x7fffffff) throw _invalid;
  return Duration(milliseconds: ms.floor());
}

/// Only the server-supplied link is for display. Keep all fields in memory.
class QrChallenge {
  const QrChallenge({
    required this.link,
    required this.trackId,
    required this.ttl,
    required this.interval,
  });

  final String link, trackId;
  final Duration ttl, interval;

  factory QrChallenge.fromResponse(Map data) {
    _number(data['expiresAt']);
    final ttl = _ttl(data['ttl']);
    final interval = _number(data['pollingInterval']);
    final link = _value(data['qrLink'], limit: 1024);
    final uri = Uri.tryParse(link);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'max.ru' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.path.length < 2 ||
        ttl == Duration.zero ||
        interval <= 0 ||
        interval > 60000) {
      throw _invalid;
    }
    return QrChallenge(
      link: link,
      trackId: _value(data['trackId']),
      ttl: ttl,
      interval: Duration(milliseconds: interval.ceil().clamp(250, 60000)),
    );
  }
}

class QrStatus {
  const QrStatus({required this.available, required this.ttl});

  final bool available;
  final Duration ttl;

  factory QrStatus.fromResponse(Map data) {
    final status = data['status'];
    if (status is! Map) throw _invalid;
    // The defaults apply to absent fields only. Explicit nulls are invalid.
    final available =
        status.containsKey('loginAvailable') ? status['loginAvailable'] : false;
    if (available is! bool) throw _invalid;
    if (status.containsKey('expiresAt')) _number(status['expiresAt']);
    return QrStatus(
      available: available,
      ttl: _ttl(status.containsKey('ttl') ? status['ttl'] : 0),
    );
  }
}

class QrResult {
  const QrResult({this.token, this.passwordTrack, this.profileId});

  final String? token, passwordTrack;
  final int? profileId;

  factory QrResult.fromResponse(Map data, {required bool allowPassword}) {
    final attrs = data['tokenAttrs'];
    if (attrs is! Map) throw _invalid;
    for (final entry in attrs.entries) {
      final attr = entry.value;
      if (entry.key is! String ||
          attr is! Map ||
          (attr.containsKey('ttl') && attr['ttl'] is! int)) {
        throw _invalid;
      }
      _value(attr['token'], limit: 65536);
    }

    // A password challenge always takes priority, even alongside LOGIN.
    if (data.containsKey('passwordChallenge')) {
      final challenge = data['passwordChallenge'];
      if (!allowPassword || challenge is! Map) throw _invalid;
      for (final key in const ['hint', 'email']) {
        if (challenge.containsKey(key) && challenge[key] is! String) {
          throw _invalid;
        }
      }
      if (challenge.containsKey('config')) {
        final config = challenge['config'];
        if (config is! Map) throw _invalid;
        for (final key in const ['passMinLen', 'passMaxLen', 'hintMaxLen']) {
          if (!config.containsKey(key)) continue;
          final n = config[key];
          if (n is! int || n < -0x80000000 || n > 0x7fffffff) throw _invalid;
        }
      }
      return QrResult(passwordTrack: _value(challenge['trackId']));
    }

    final login = attrs['LOGIN'];
    final profile = data['profile'];
    final contact = profile is Map ? profile['contact'] : null;
    final id = contact is Map ? contact['id'] : null;
    if (login is! Map || id is! int || id <= 0) throw _invalid;
    return QrResult(token: login['token'] as String, profileId: id);
  }
}
