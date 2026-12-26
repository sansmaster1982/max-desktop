part of 'max_client.dart';

/// This value is an authorization request. Never open it as a URL or put it
/// in route names, logs, analytics, persistent state or a general QR handler.
final class DeviceQrCode {
  DeviceQrCode._(this._link);

  static final _format = RegExp(
    r'^https://max\.ru/:auth/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static const confirmationWindow = Duration(seconds: 45);
  final Stopwatch _age = Stopwatch()..start();
  final String _link;
  bool _consumed = false;

  static DeviceQrCode? tryParse(String? raw) {
    // Match the original bytes, before URI parsing or normalization.
    if (raw == null || raw.length != 57 || !_format.hasMatch(raw)) return null;
    return DeviceQrCode._(raw);
  }

  Duration get remaining => confirmationWindow - _age.elapsed;

  // A local visual cross-check between two MAXIM screens. This is not a
  // server-verified device name, a second factor or proof of device identity.
  String get fingerprint {
    final digest = sha256.convert('MAXIM QR v1/$_link'.codeUnits).toString();
    return '${digest.substring(0, 4)} ${digest.substring(4, 8)}'.toUpperCase();
  }
}

enum DeviceQrError implements Exception {
  unavailable('Для подтверждения нужен мобильный сеанс MAXIM.'),
  changed('Вход или подключение изменились. Отсканируйте код заново.'),
  expired('Время подтверждения вышло. Получите новый QR-код.'),
  refused('MAX отклонил вход. Проверьте устройство и срок действия QR-кода.'),
  unknown(
    'Нет подтверждения от MAX. Проверьте список устройств. Запрос повторно не отправлялся.',
  );

  const DeviceQrError(this._message);
  final String _message;
  String get message => uiText(_message);
}

Future<void> _approveDeviceQr(
  MaxClient client,
  DeviceQrCode code,
  Object login,
  int owner,
  bool Function() canSend,
) async {
  bool sameLogin() =>
      owner > 0 &&
      client.myProfileId == owner &&
      identical(login, client.callSession) &&
      client.canApproveDeviceQr;
  bool ready() => sameLogin() && code.remaining > Duration.zero && canSend();

  if (!client.canApproveDeviceQr) throw DeviceQrError.unavailable;
  if (client._approvingDeviceQr || code._consumed || !sameLogin()) {
    throw DeviceQrError.changed;
  }
  if (code.remaining <= Duration.zero) throw DeviceQrError.expired;
  if (!canSend()) throw DeviceQrError.changed;
  code._consumed = true;
  client._approvingDeviceQr = true;
  try {
    // The existing signed-in connection is the only transport. No new
    // login, token transfer, retry queue, or fallback on a lost reply.
    final frame = await client._request(
      MaxOp.qrApprove,
      {'qrLink': code._link},
      forCall: login,
      canSend: ready,
      timeout: const Duration(seconds: 15),
    );
    if (!sameLogin() || frame.opcode != MaxOp.qrApprove) {
      throw DeviceQrError.unknown;
    }
    if (frame.cmd == 3) throw DeviceQrError.refused;
    if (frame.cmd != 1) throw DeviceQrError.unknown;
    if (frame.body.isEmpty) return;
    final result = MaxCodec.unpackQr(frame.body);
    if (result is! Map) throw DeviceQrError.unknown;
    if (MaxClient._hasAuthError(result['error']) ||
        MaxClient._hasAuthError(result['errorCode']) ||
        const [
          'ok',
          'success',
          'approved',
          'valid',
        ].any((key) => result.containsKey(key) && result[key] != true)) {
      throw DeviceQrError.refused;
    }
    if (result.isNotEmpty &&
        !const ['ok', 'success', 'approved'].any((k) => result[k] == true)) {
      throw DeviceQrError.unknown;
    }
  } on DeviceQrError {
    rethrow;
  } catch (_) {
    throw DeviceQrError.unknown;
  } finally {
    client._approvingDeviceQr = false;
  }
}
