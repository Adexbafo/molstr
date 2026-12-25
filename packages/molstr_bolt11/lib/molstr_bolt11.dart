import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'src/bolt11_native.dart';

export 'src/cargo_build_args.dart';
export 'src/hybrid_backup.dart';

/// Known-answer BOLT11 vectors used by [probeBolt11NativeRuntime] to confirm
/// the bundled Rust `lightning-invoice` + `secp256k1` native asset is loaded
/// and enforcing positive, checksum, and low-S invariants.
const String _probeValidExplicitN =
    'lnbc1pj48ugqdqlwp6kymrfvvs8getnwssxv6tcw36hyegpp5qgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqsp5qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvps9qrsgqcqpjnp4qvdcf32k0vfxgsyet5ldt246q4jaw8scx3sysx0lnstlt6w4m5rc7y0nwyfswchwr6gtkweup8kfl8e5kyx0etr9ntkdv6r9qcazw2dtsqw6q0knszjufd3gfyt6ravgecs4yh6mc4n9sm4g7ckj8csr2r7qquwmwyu';
const String _probeTamperedChecksum =
    'lnbc1pj48ugqdqlwp6kymrfvvs8getnwssxv6tcw36hyegpp5qgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqsp5qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvps9qrsgqcqpjnp4qvdcf32k0vfxgsyet5ldt246q4jaw8scx3sysx0lnstlt6w4m5rc7y0nwyfswchwr6gtkweup8kfl8e5kyx0etr9ntkdv6r9qcazw2dtsqw6q0knszjufd3gfyt6ravgecs4yh6mc4n9sm4g7ckj8csr2r7qquwmwyq';
const String _probeHighSExplicitN =
    'lnbc25m1p70xwfzpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2pkx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaqnp4q0n326hr8v9zprg8gsvezcch06gfaqqhde2aj730yg0durunfhv66sp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs9qrsgqsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygsp5cfzp9ugllvk03rltd6hvndxj26ux6gcxc5azyxk060rj9tzghct5zvjlps76gx8wpq5yuu79688k8gnm2c0al6v608s96l0xzrrlqqwnzxmu';

/// Fail-closed availability status for the bundled `molstr_bolt11` native asset.
enum Bolt11NativeRuntimeStatus {
  /// The native Rust verifier loaded and passed positive and negative
  /// known-answer vectors.
  ready,

  /// The native asset could not be loaded or failed a known-answer vector.
  unavailable,
}

/// Verifies at runtime that the `molstr_bolt11` native code asset is bundled,
/// callable via FFI, accepts a known-valid explicit-`n` BOLT11 vector, and
/// rejects both checksum-tampered and high-S vectors.
Bolt11NativeRuntimeStatus probeBolt11NativeRuntime({
  bool Function(String)? verify,
}) {
  final check = verify ?? isBolt11SignatureValid;
  try {
    if (!check(_probeValidExplicitN)) {
      return Bolt11NativeRuntimeStatus.unavailable;
    }
    if (check(_probeTamperedChecksum)) {
      return Bolt11NativeRuntimeStatus.unavailable;
    }
    if (check(_probeHighSExplicitN)) {
      return Bolt11NativeRuntimeStatus.unavailable;
    }
    return Bolt11NativeRuntimeStatus.ready;
  } catch (_) {
    return Bolt11NativeRuntimeStatus.unavailable;
  }
}

/// Checks the BOLT11 signature and the parser's structural invariants.
///
/// This does not authenticate the payee or prove settlement; with no explicit
/// payee key, a signature permits recovery of *a* key, not a known identity.
/// Does not enforce zap binding, expiration, amount or network policy. Never
/// use alone to authorize a zap badge or payment.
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
