import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'src/bolt11_native.dart';

/// Checks the BOLT11 signature and the parser's structural invariants.
///
/// This does not authenticate the payee or prove settlement; with no explicit
/// payee key, a signature permits recovery of *a* key, not a known identity.
/// Does not enforce zap binding, expiration, amount or network policy. Never
/// use alone to authorize a zap badge or payment. This is isolated from flows.
/// Invalid input and native loading errors fail closed.
bool isBolt11SignatureValid(String invoice) {
  if (invoice.isEmpty || invoice.length > 4096) return false;
  if (invoice.codeUnits.any((value) => value > 127)) return false;
  final bytes = ascii.encode(invoice);
  Pointer<Uint8>? buffer;
  try {
    buffer = calloc<Uint8>(bytes.length);
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    return validateNative(buffer, bytes.length) == 1;
  } catch (_) {
    return false;
  } finally {
    if (buffer != null) calloc.free(buffer);
  }
}
