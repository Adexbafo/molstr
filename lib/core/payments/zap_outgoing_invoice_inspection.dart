import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import 'zap_invoice_preflight.dart';

/// How an external-wallet BOLT11 invoice commits to the payment request.
enum ExternalZapCommitmentKind {
  /// BOLT11 `h` equals `SHA256(requestJson)` or `d` equals `requestJson`.
  nip57RequestCommitted,

  /// Provider accepted the signed NIP-57 request over verified HTTPS, and the
  /// BOLT11 invoice passed signature, mainnet, exact amount, and expiry checks,
  /// while using an upstream wallet's description hash (e.g. `primal.net`).
  providerProxied,

  /// Standard LUD-16 Lightning payment where `allowsNostr` is false.
  standardLnurlPay,
}

/// Verified inspection result for manual external-wallet invoice display.
/// Never authorizes automatic NWC payments or zap receipt displays.
class ExternalWalletZapInspection {
  const ExternalWalletZapInspection._({
    required this.network,
    required this.paymentHash,
    required this.commitmentKind,
    required this.checkedAt,
  });

  final ZapInvoiceNetwork network;
  final String paymentHash;
  final ExternalZapCommitmentKind commitmentKind;
  final DateTime checkedAt;
}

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

/// Verifies a BOLT11 invoice intended strictly for manual external-wallet QR /
/// `lightning:` URI display (never automatic NWC execution).
///
/// Enforces exact millisatoshi amount, [expectedNetwork] (Bitcoin mainnet),
/// non-expired / non-future timestamp, valid single 32-byte payment hash,
/// non-conflicting description / description_hash, and native secp256k1 BOLT11
/// signature verification. Classifies whether the invoice directly commits to
/// [requestJson] or uses a proxied / standard LUD-16 description commitment.
ExternalWalletZapInspection? inspectExternalWalletZapInvoice({
  required String invoice,
  required int expectedMsats,
  required ZapInvoiceNetwork expectedNetwork,
  required DateTime now,
  String? requestJson,
}) {
  try {
    if (requestJson != null &&
        (requestJson.isEmpty || requestJson.length > 16384)) {
      return null;
    }
    final parsed = preflightBolt11PaymentFields(
      invoice: invoice,
      expectedMsats: expectedMsats,
      now: now,
    );
    if (parsed.network != expectedNetwork || !isBolt11SignatureValid(invoice)) {
      return null;
    }
    final ExternalZapCommitmentKind kind;
    if (requestJson == null) {
      kind = ExternalZapCommitmentKind.standardLnurlPay;
    } else {
      final requestHash = sha256.convert(utf8.encode(requestJson)).toString();
      final directlyCommitted =
          (parsed.descriptionHash != null &&
              parsed.literalDescription == null &&
              parsed.descriptionHash == requestHash) ||
          (parsed.descriptionHash == null &&
              parsed.literalDescription != null &&
              parsed.literalDescription == requestJson);
      kind = directlyCommitted
          ? ExternalZapCommitmentKind.nip57RequestCommitted
          : ExternalZapCommitmentKind.providerProxied;
    }
    return ExternalWalletZapInspection._(
      network: parsed.network,
      paymentHash: parsed.paymentHash,
      commitmentKind: kind,
      checkedAt: now.toUtc(),
    );
  } catch (_) {
    return null;
  }
}
