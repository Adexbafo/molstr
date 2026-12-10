import '../nostr/nostr_event.dart';

class ZapReceipt {
  const ZapReceipt({
    required this.amountMsats,
    required this.senderPubkey,
    required this.recipientPubkey,
    required this.comment,
    this.eventId,
  });

  final int amountMsats;
  final String senderPubkey;
  final String recipientPubkey;
  final String comment;
  final String? eventId;
}

/// Fail closed until receipts can be bound to the recipient's authenticated
/// provider and their BOLT11 invoice can be validated. A signed request alone
/// is not evidence of a payment: anyone can wrap it in a forged receipt.
/// Returning null means verification is unavailable, not that no zap exists.
ZapReceipt? validateZapReceipt(NostrEvent receipt) => null;
