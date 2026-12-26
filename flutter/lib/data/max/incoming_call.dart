part of 'max_client.dart';

// Session-scoped metadata only. No SDK request is needed to show an invitation.
final class _IncomingCalls {
  _IncomingCalls(Object? contacts) {
    if (contacts is! List) return;
    for (final item in contacts.whereType<Map>()) {
      final profile = item['contact'] ?? item;
      if (profile is! Map || profile['id'] is! int) continue;
      final flags = profile['flags'];
      final options = profile['options'];
      final bot =
          profile.containsKey('flags')
              ? flags is int &&
                  flags >= 0 &&
                  flags < (1 << 31) &&
                  (flags & 2) != 0
              : (options is Map && options['BOT'] == true ||
                  options is List && options.contains('BOT'));
      if (bot) _bots.add(profile['id'] as int);
    }
  }

  final _bots = <int>{};
  final _seen = <String>{};

  void offer(MaxClient client, Object? data) {
    final session = client.callSession;
    final owner = client.myProfileId;
    if (session is! _CallSession ||
        session.type != 'WEB' ||
        owner == null ||
        owner <= 0 ||
        data is! Map ||
        !client._callOffers.hasListener) {
      return;
    }
    final caller = data['callerId'];
    final chat = data['chatId'];
    final id = data['conversationId'];
    final vcp = data['vcp'];
    final type = data['type'];
    if (caller is! int ||
        caller <= 0 ||
        caller == owner ||
        _bots.contains(caller) ||
        chat is! int ||
        chat == 0 ||
        (type != 'AUDIO' && type != 'VIDEO') ||
        id is! String ||
        id.length > 256 ||
        id.trim().isEmpty ||
        vcp is! String ||
        vcp.length > 262144 ||
        vcp.trim().isEmpty) {
      return;
    }
    final offer = IncomingCallNotice._(
      client,
      session,
      owner,
      caller,
      chat,
      id,
      vcp,
      type == 'VIDEO',
    );
    if (!offer.isCurrentFor(client) || !_seen.add(id)) return;
    if (_seen.length > 2048) _seen.remove(_seen.first);
    client._callOffers.add(offer);
  }
}

/// An opaque invitation tied to the client and exact login which received it.
/// The SDK payload may contain transport credentials. Never log or store it.
final class IncomingCallNotice {
  IncomingCallNotice._(
    this._client,
    this._session,
    this._owner,
    this.callerId,
    this.chatId,
    this._id,
    this._vcp,
    this.video,
  );

  final MaxClient _client;
  final Object _session;
  final int _owner;
  final int callerId;
  final int chatId;
  final bool video;
  final String _id;
  final String _vcp;
  bool _claimed = false;

  bool isCurrentFor(MaxClient client) {
    if (!identical(client, _client) ||
        !identical(_session, client.callSession) ||
        client.myProfileId != _owner) {
      return false;
    }
    try {
      client._checkCallConfig();
      return true;
    } on MaxError {
      return false;
    }
  }

  ({String conversationId, String vcp}) claimFor(MaxClient client) {
    if (_claimed || !isCurrentFor(client)) throw const FormatException();
    _claimed = true;
    return (conversationId: _id, vcp: _vcp);
  }
}
