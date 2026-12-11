import 'package:molstr_bolt11/molstr_bolt11.dart';

import 'zap_invoice_preflight.dart';

/// Evidence that a single outgoing invoice passed local checks at [checkedAt].
///
/// This is NOT permission to pay: it does not authenticate the intended payee,
/// the profile, the LNURL server, its callback, the wallet, or current routing.
/// It does not prove a payment. Do not wire this result to payment or UI yet.
class OutgoingZapInvoiceInspection {
  const OutgoingZapInvoiceInspection._({
    required this.network,
    required this.paymentHash,
    required this.checkedAt,
  });

  final ZapInvoiceNetwork network;
  final String paymentHash;
  final DateTime checkedAt;
}

/// Isolated local inspection of the *exact* outgoing invoice and zap request.
///
/// This checks the amount, network, time, description commitment, and BOLT11
/// parser/signature. The `requestJson` must be precisely the bytes sent to the
/// LNURL callback, not a reconstructed JSON representation. Both that request
/// and its intended recipient still need independent authentication.
///
/// The native signature check may recover a key for invoices without an `n`
/// field. Recovery does not authenticate the intended recipient; even modified
/// invoices may pass with a different recovered key. The result must never be
/// used by itself to authorize an NWC payment, external invoice, or receipt.
///
/// This function is synchronous. It is used to gate external-wallet invoice
/// display, and is intentionally not connected to automatic NWC payments or
/// receipt displays. Callers must bound concurrency, check current time and
/// routing at point of use, and never treat a valid result as payee identity.
OutgoingZapInvoiceInspection? inspectOutgoingZapInvoice({
  required String invoice,
  required int expectedMsats,
  required String requestJson,
  required ZapInvoiceNetwork expectedNetwork,
  required DateTime now,
}) {
  try {
    if (requestJson.isEmpty || requestJson.length > 16384) return null;
    final details = preflightZapInvoice(
      invoice: invoice,
      expectedMsats: expectedMsats,
      requestJson: requestJson,
      now: now,
    );
    if (details.network != expectedNetwork ||
        !isBolt11SignatureValid(invoice)) {
      return null;
    }
    return OutgoingZapInvoiceInspection._(
      network: details.network,
      paymentHash: details.paymentHash,
      checkedAt: now.toUtc(),
    );
  } catch (_) {
    return null;
  }
}
