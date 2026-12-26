/// Same binding for chat UI and background retries, even with no open screen.
/// Acquired synchronously before changing protection or committing a retry.
/// A remote send already submitted to the transport cannot be recalled.
abstract final class DarkOutboxPolicy {
  static String binding(int owner, int chatId, bool group, int? peer) {
    final scope = group || peer == null ? 'chat_$chatId' : 'peer_$peer';
    return 'maxim_dm_v1_${owner}_$scope';
  }

  // Only policy changes need exclusive access. In particular a slow retry
  // must not stop another foreground send or a push for the same dialog.
  static final _changing = <String, Set<void Function()>>{};
  static final _sending = <String, int>{};

  // A notification must not hold up an actual protection change. Drop its
  // text instead if a change overlaps any of its asynchronous checks.
  static int _revision = 0;
  static int? get previewRevision => _changing.isEmpty ? _revision : null;

  static bool acquire(String binding) {
    if (_changing.containsKey(binding) || _sending.containsKey(binding)) {
      return false;
    }
    _changing[binding] = {};
    _revision++;
    return true;
  }

  static void release(String binding) {
    final deferred = _changing.remove(binding);
    if (deferred == null) return;
    for (final resume in deferred) {
      resume();
    }
  }

  static bool beginDelivery(String binding, {void Function()? resume}) {
    final deferred = _changing[binding];
    if (deferred != null) {
      if (resume != null) deferred.add(resume);
      return false;
    }
    _sending[binding] = (_sending[binding] ?? 0) + 1;
    return true;
  }

  static void endDelivery(String binding) {
    final count = _sending[binding]!;
    if (count == 1) {
      _sending.remove(binding);
    } else {
      _sending[binding] = count - 1;
    }
  }
}
