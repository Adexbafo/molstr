import 'package:crypto/crypto.dart';

import 'nwc.dart';

/// Narrow, local observations only. Neither outcome proves settlement.
enum ZapNwcResponseObservation {
  /// A verified response was not available or lacked a matching preimage.
  /// This does not imply failure or permit retrying.
  unknown,

  /// The supplied response contains a preimage matching the supplied hash.
  /// It is not independent settlement proof or authorization for another pay.
  matchingPreimage,
}

/// Experimental isolated response inspection, NOT a payment or retry decision.
///
/// The caller must supply an independently known request ID and payment hash.
/// `NwcResponse` is constructible and does NOT itself prove that the response
/// was signed, correctly correlated, or obtained from the expected wallet.
/// The caller must authenticate the response first; this routine cannot do so.
/// The experimental transport hook can expose an ID before publication, but
/// does not establish authentication, persistence or freshness. Cooperative
/// cancellation is optional and cannot retract an attempted publication. A
/// future integration still needs a reviewed correlation/recovery design.
///
/// Never show [ZapNwcResponseObservation.matchingPreimage] as independently
/// proven settlement. No raw preimage, response text, or wallet data is logged
/// or returned here. Errors, null, malformed inputs and mismatches are unknown,
/// not failures, and must never trigger an automatic retry.
ZapNwcResponseObservation inspectZapNwcResponse({
  required NwcResponse? response,
  required String expectedRequestId,
  required String expectedPaymentHash,
}) {
  const unknown = ZapNwcResponseObservation.unknown;
  try {
    final hex64 = RegExp(r'^[a-fA-F0-9]{64}$');
    if (response == null ||
        !hex64.hasMatch(expectedRequestId) ||
        !hex64.hasMatch(expectedPaymentHash) ||
        !hex64.hasMatch(response.requestId) ||
        response.requestId.toLowerCase() != expectedRequestId.toLowerCase() ||
        response.resultType != 'pay_invoice' ||
        !response.success ||
        response.errorCode != null ||
        response.errorMessage != null) {
      return unknown;
    }
    final preimage = response.result['preimage'];
    if (preimage is! String || !hex64.hasMatch(preimage)) return unknown;
    final bytes = List<int>.generate(
        32, (i) => int.parse(preimage.substring(i * 2, i * 2 + 2), radix: 16),
        growable: false);
    if (sha256.convert(bytes).toString() != expectedPaymentHash.toLowerCase()) {
      return unknown;
    }
    return ZapNwcResponseObservation.matchingPreimage;
  } catch (_) {
    return unknown;
  }
}
