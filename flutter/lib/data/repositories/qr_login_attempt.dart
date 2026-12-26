import 'dart:async';

import '../../core/errors.dart';
import '../max/max_client.dart';
import '../max/qr_auth.dart';

/// One explicit attempt on the signed-out client. Neither the tracking ID nor
/// the eventual credentials are exposed to the widget that renders the code.
class QrLoginAttempt {
  QrLoginAttempt(this._client);

  final MaxClient _client;
  String? _passwordTrack;
  Timer? _deadline;
  Timer? _poll;
  Completer<void>? _wake;
  void Function()? _abort;
  DateTime? _expires;
  bool _started = false;
  bool _cancelled = false;
  bool _expired = false;
  bool _committing = false;
  Future<void>? _closing;

  bool get expired => _expired;
  bool get committing => _committing;

  void _stopTimers() {
    _deadline?.cancel();
    _poll?.cancel();
    _wake?.complete();
    _wake = null;
  }

  Future<void> cancel() async {
    if (_committing) return;
    _cancelled = true;
    _passwordTrack = null;
    _stopTimers();
    _abort?.call();
    _abort = null;
    await (_closing ??= _client.close());
  }

  // Do not keep a stale code visible until an in-flight socket times out.
  // The client also rejects results from a closed connection by epoch.
  Future<T> _interruptible<T>(Future<T> request) async {
    final cancelled = Completer<T>();
    _abort =
        () => cancelled.completeError(const MaxNotConnected('QR login ended'));
    try {
      return await Future.any([request, cancelled.future]);
    } finally {
      _abort = null;
    }
  }

  void _expire() {
    _expired = true;
    unawaited(cancel());
  }

  void checkActive() {
    if (_expires != null && !DateTime.now().isBefore(_expires!)) _expire();
    if (_cancelled) throw const MaxNotConnected('QR login ended');
  }

  // Past this point the account was verified. Do not interrupt a partially
  // written keychain entry. SessionController serializes logout with this write.
  void commit() {
    checkActive();
    _committing = true;
  }

  Future<QrResult> receive({
    required void Function(String link, DateTime expires) onCode,
    required void Function() onApproved,
  }) async {
    if (_started) throw StateError('QR login already started');
    _started = true;
    checkActive();
    await _interruptible(_client.connectQr());
    checkActive();
    final code = await _interruptible(_client.createQr());
    checkActive();
    void deadline(Duration ttl) {
      final end = DateTime.now().add(ttl);
      // Server status may shorten the remaining lifetime, never extend it.
      if (_expires != null && !end.isBefore(_expires!)) return;
      _expires = end;
      _deadline?.cancel();
      _deadline = Timer(ttl, _expire);
      onCode(code.link, end);
    }

    try {
      deadline(code.ttl);
      while (true) {
        checkActive();
        final wake = _wake = Completer<void>();
        _poll = Timer(code.interval, () {
          _wake = null;
          wake.complete();
        });
        await wake.future;
        checkActive();
        final status = await _interruptible(_client.pollQr(code.trackId));
        checkActive();
        if (status.available) break;
        if (status.ttl <= Duration.zero) {
          _expire();
          checkActive();
        }
        deadline(status.ttl);
      }
    } finally {
      _stopTimers();
      _expires = null;
    }
    onApproved();
    checkActive();
    final result = await _interruptible(_client.finishQr(code.trackId));
    checkActive();
    _passwordTrack = result.passwordTrack;
    return result;
  }

  Future<QrResult> confirm(String password) async {
    checkActive();
    final track = _passwordTrack;
    if (track == null || password.isEmpty) throw const InvalidSession();
    _passwordTrack = null;
    final result = await _interruptible(
      _client.confirmQrPassword(track, password),
    );
    checkActive();
    return result;
  }
}
