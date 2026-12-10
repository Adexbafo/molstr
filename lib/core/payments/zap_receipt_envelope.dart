import '../nostr/nostr_event.dart';
import '../nostr/safe_json.dart';

/// A structurally checked receipt envelope. This is NOT a validated zap: the
/// invoice is still unverified, and the caller is responsible for obtaining
/// the expected provider key securely from the recipient's current signed profile.
/// It must never be used to display a trusted sender/total or authorize payment.
class ZapReceiptEnvelope {
  const ZapReceiptEnvelope({
    required this.receipt,
    required this.request,
    required this.invoice,
    required this.exactDescription,
    required this.amountMsats,
  });

  final NostrEvent receipt;
  final NostrEvent request;
  final String invoice;
  final String exactDescription;
  final int amountMsats;
}

/// Strict first-stage checks for a note zap; returns null on ambiguity.
///
/// This intentionally does not support profile, addressable, or split zaps.
/// A public key from a receipt or request is NOT an authenticated provider key.
/// The function has no network access and does not prove payment or validate a
/// BOLT11 invoice. Production zap displays remain disabled until all stages
/// can be enforced together.
ZapReceiptEnvelope? inspectZapReceiptEnvelope({
  required NostrEvent receipt,
  required NostrEvent target,
  required String expectedProvider,
}) {
  try {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedProvider) ||
        receipt.kind != 9735 ||
        receipt.pubkey != expectedProvider ||
        !receipt.verify() ||
        target.kind != 1 ||
        !target.verify() ||
        target.tags.any((t) => t.isNotEmpty && t[0] == 'zap')) {
      return null;
    }
    // Addressable targets and split payments require a different target and
    // recipient authorization policy; reject them rather than guessing.
    if (receipt.tags.any((t) => t.isNotEmpty && t[0] == 'a')) return null;
    final recipient = _one(receipt.tags, 'p');
    final event = _one(receipt.tags, 'e');
    final description = _one(receipt.tags, 'description');
    final invoice = _one(receipt.tags, 'bolt11');
    if (recipient != target.pubkey ||
        event != target.id ||
        description == null ||
        description.length > 16384 ||
        invoice == null ||
        invoice.isEmpty ||
        invoice.length > 4096) {
      return null;
    }
    final decoded = safeJsonDecode(description);
    if (decoded is! Map<String, dynamic>) return null;
    final request = NostrEvent.fromJsonVerified(decoded);
    if (request == null || request.kind != 9734) return null;
    if (request.tags.any((t) => t.isNotEmpty && t[0] == 'a')) return null;
    if (_one(request.tags, 'p') != recipient ||
        _one(request.tags, 'e') != event) {
      return null;
    }
    final requestProviders = _matching(request.tags, 'P');
    if (requestProviders.length > 1 ||
        (requestProviders.isNotEmpty &&
            (requestProviders.single.length < 2 ||
                requestProviders.single[1] != expectedProvider))) {
      return null;
    }
    final amountValue = _one(request.tags, 'amount');
    if (amountValue == null ||
        !RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(amountValue)) {
      return null;
    }
    final amount = int.tryParse(amountValue);
    if (amount == null || amount <= 0 || amount > 2100000000000000000) {
      return null;
    }
    final receiptAmounts = _matching(receipt.tags, 'amount');
    if (receiptAmounts.length > 1 ||
        (receiptAmounts.isNotEmpty &&
            (receiptAmounts.single.length < 2 ||
                receiptAmounts.single[1] != amountValue))) {
      return null;
    }
    final senders = _matching(receipt.tags, 'P');
    if (senders.length > 1 ||
        (senders.isNotEmpty &&
            (senders.single.length < 2 ||
                senders.single[1] != request.pubkey))) {
      return null;
    }
    return ZapReceiptEnvelope(
      receipt: receipt,
      request: request,
      invoice: invoice,
      exactDescription: description,
      amountMsats: amount,
    );
  } catch (_) {
    return null;
  }
}

List<List<String>> _matching(List<List<String>> tags, String name) =>
    tags.where((tag) => tag.isNotEmpty && tag[0] == name).toList();

String? _one(List<List<String>> tags, String name) {
  final matching = _matching(tags, name);
  if (matching.length != 1 || matching.single.length < 2) return null;
  return matching.single[1];
}
