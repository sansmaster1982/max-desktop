final _decimal = RegExp(r'^-?[0-9]+$');

/// MAX can send an integer as a decimal string. Parsing via double would
/// silently round 64-bit IDs and could associate the wrong attachment.
int? maxWireInt(Object? value) {
  if (value is int) return value;
  if (value is! String || value.length > 20 || !_decimal.hasMatch(value)) {
    return null;
  }
  return int.tryParse(value, radix: 10);
}
