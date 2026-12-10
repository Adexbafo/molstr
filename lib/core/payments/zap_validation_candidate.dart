import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import '../nostr/nip19.dart';
import '../nostr/nostr_event.dart';
import 'zap_invoice_preflight.dart';
import 'zap_provider_resolver.dart';
import 'zap_receipt_envelope.dart';

/// An isolated result for integration testing, NOT a display/payment authority.
/// All fields are immutable snapshots. The provider is asserting payment; even
/// a correct preimage is not an independent proof of settlement. No invoice
/// node key is necessarily tied to the human recipient.
///
/// A future caller must recheck profile/routing freshness at the point of use,
/// enforce TTL/invalidation, deduplicate by network and paymentHash, bound CPU
/// and concurrency, and show the privacy notice before lookups. This type is not
/// used by the production UI, notification or payment paths.
class ZapValidationCandidate {
  const ZapValidationCandidate({
    required this.receiptId,
    required this.requestId,
    required this.invoiceFingerprint,
    required this.targetId,
    required this.recipientPubkey,
    required this.senderPubkey,
    required this.providerPubkey,
    required this.providerResolution,
    required this.profileId,
    required this.routingGeneration,
    required this.network,
    required this.paymentHash,
    required this.amountMsats,
  });

  final String receiptId;
  final String requestId;
  final String invoiceFingerprint;
  final String targetId;
  final String recipientPubkey;
  final String senderPubkey;
  final String providerPubkey;
  final ZapProviderResolution providerResolution;
  final String profileId;
  final int routingGeneration;
  final ZapInvoiceNetwork network;
  final String paymentHash;
  final int amountMsats;

  /// Lifecycle check only, not authorization to display or pay. Call again at
  /// point of use and additionally enforce aggregation/deduplication policy.
  bool isStillCurrent({
    required ZapProviderResolver resolver,
    required int Function() currentRoutingGeneration,
    required bool Function(String recipientPubkey, String profileId)
        isCurrentProfile,
  }) {
    try {
      return providerResolution.key == providerPubkey &&
          providerResolution.profileId == profileId &&
          providerResolution.routingGeneration == routingGeneration &&
          currentRoutingGeneration() == routingGeneration &&
          resolver.isCurrent(providerResolution) &&
          isCurrentProfile(recipientPubkey, profileId);
    } catch (_) {
      return false;
    }
  }
}

/// Performs the combined checks in isolation; returns null on any failure.
///
/// The caller supplies the newest verified profile it has observed and a
/// freshness callback. Relay omission means "newest observed" is not proof of
/// the global latest profile. The resolver MUST use the reviewed, pinned HTTPS
/// transport and the SAME routing-generation source; this cannot be guaranteed
/// by the type system. Never resolve any URL from a receipt or request.
///
/// Historical receipts use the provider-signed receipt time to check invoice
/// expiry, not the current wall clock. This intentionally rejects invoices
/// whose asserted receipt time is outside their validity interval (with the
/// existing 60-second future skew). It can reject legitimate older zaps when
/// providers publish late or use inaccurate clocks.
Future<ZapValidationCandidate?> inspectZapValidationCandidate({
  required NostrEvent receipt,
  required NostrEvent target,
  required NostrEvent recipientProfile,
  required ZapProviderResolver resolver,
  required int Function() routingGeneration,
  required bool Function(String recipientPubkey, String profileId)
      isCurrentProfile,
  required ZapInvoiceNetwork expectedNetwork,
  DateTime? now,
}) async {
  try {
    final generation = routingGeneration();
    final local = _inspectLocal((
      receipt: receipt,
      target: target,
      profile: recipientProfile,
      network: expectedNetwork,
      nowSeconds: (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000
    ));
    if (local == null) return null;
    return await _authenticate(
        local, resolver, routingGeneration, isCurrentProfile, generation,
        offThread: false);
  } catch (_) {
    return null;
  }
}

typedef _LocalInput = ({
  NostrEvent receipt,
  NostrEvent target,
  NostrEvent profile,
  ZapInvoiceNetwork network,
  int nowSeconds
});

class _LocalZap {
  const _LocalZap(
      {required this.receiptId,
      required this.requestId,
      required this.invoiceFingerprint,
      required this.targetId,
      required this.recipient,
      required this.sender,
      required this.provider,
      required this.profile,
      required this.network,
      required this.paymentHash,
      required this.amountMsats});
  final String receiptId;
  final String requestId;
  final String invoiceFingerprint;
  final String targetId;
  final String recipient;
  final String sender;
  final String provider;
  final NostrEvent profile;
  final ZapInvoiceNetwork network;
  final String paymentHash;
  final int amountMsats;
}

/// Run bounded local signature/invoice checks in a worker, then authenticate
/// the provider with the resolver's off-thread profile check. This does not
/// limit the number of concurrent calls: use the bounded workflow, not this
/// function directly for untrusted batches. It is not wired to the UI.
Future<ZapValidationCandidate?> inspectZapCandidateOffThread({
  required NostrEvent receipt,
  required NostrEvent target,
  required NostrEvent recipientProfile,
  required ZapProviderResolver resolver,
  required int Function() routingGeneration,
  required bool Function(String recipientPubkey, String profileId)
      isCurrentProfile,
  required ZapInvoiceNetwork expectedNetwork,
  DateTime? now,
}) async {
  try {
    final generation = routingGeneration();
    if (!isCurrentProfile(target.pubkey, recipientProfile.id)) return null;
    final r = _boundedCopy(receipt, receipt: true, maxContent: 4096);
    final t = _boundedCopy(target, maxContent: 96000);
    final p = _boundedCopy(recipientProfile, maxContent: 16384);
    if (r == null || t == null || p == null) return null;
    final input = (
      receipt: r,
      target: t,
      profile: p,
      network: expectedNetwork,
      nowSeconds: (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000
    );
    final local = await compute(_inspectLocal, input);
    if (local == null) return null;
    return await _authenticate(
        local, resolver, routingGeneration, isCurrentProfile, generation,
        offThread: true);
  } catch (_) {
    return null;
  }
}

NostrEvent? _boundedCopy(NostrEvent event,
    {required int maxContent, bool receipt = false}) {
  if (event.id.length != 64 ||
      event.pubkey.length != 64 ||
      event.sig.length != 128 ||
      event.content.length > maxContent ||
      event.tags.length > 128) {
    return null;
  }
  var total = 0;
  final tags = <List<String>>[];
  for (final tag in event.tags) {
    if (tag.length > 16) return null;
    final copied = <String>[];
    for (var i = 0; i < tag.length; i++) {
      final value = tag[i];
      var limit = 2048;
      if (receipt && i == 1 && tag.isNotEmpty) {
        if (tag[0] == 'description') limit = 16384;
        if (tag[0] == 'bolt11') limit = 4096;
      }
      total += value.length;
      if (value.length > limit || total > 32768) return null;
      copied.add(value);
    }
    tags.add(copied);
  }
  return NostrEvent(
      id: event.id,
      pubkey: event.pubkey,
      createdAt: event.createdAt,
      kind: event.kind,
      tags: tags,
      content: event.content,
      sig: event.sig);
}

_LocalZap? _inspectLocal(_LocalInput input) {
  try {
    final receipt = NostrEvent.fromJsonVerified(input.receipt.toJson());
    final target = NostrEvent.fromJsonVerified(input.target.toJson());
    final profile = NostrEvent.fromJsonVerified(input.profile.toJson());
    if (receipt == null ||
        target == null ||
        profile == null ||
        profile.kind != 0 ||
        profile.pubkey != target.pubkey ||
        receipt.createdAt < 0 ||
        receipt.createdAt > input.nowSeconds + 60) {
      return null;
    }
    // Claimed signer is not trusted until the separate provider lookup.
    final envelope = inspectZapReceiptEnvelope(
        receipt: receipt, target: target, expectedProvider: receipt.pubkey);
    if (envelope == null ||
        !_optionalKindMatches(envelope.request, target.kind) ||
        !_optionalKindMatches(receipt, target.kind)) {
      return null;
    }
    final providerUri = zapProviderUriFromProfile(profile);
    if (providerUri == null ||
        !_optionalLnurlMatches(envelope.request, providerUri)) {
      return null;
    }
    final invoice = preflightZapInvoice(
        invoice: envelope.invoice,
        expectedMsats: envelope.amountMsats,
        requestJson: envelope.exactDescription,
        now: DateTime.fromMillisecondsSinceEpoch(receipt.createdAt * 1000,
            isUtc: true));
    if (invoice.network != input.network ||
        !isBolt11SignatureValid(envelope.invoice) ||
        !_optionalPreimageMatches(receipt, invoice.paymentHash)) {
      return null;
    }
    return _LocalZap(
        receiptId: receipt.id,
        requestId: envelope.request.id,
        invoiceFingerprint: sha256
            .convert(ascii.encode(envelope.invoice.toLowerCase()))
            .toString(),
        targetId: target.id,
        recipient: target.pubkey,
        sender: envelope.request.pubkey,
        provider: receipt.pubkey,
        profile: profile,
        network: invoice.network,
        paymentHash: invoice.paymentHash,
        amountMsats: envelope.amountMsats);
  } catch (_) {
    return null;
  }
}

Future<ZapValidationCandidate?> _authenticate(
    _LocalZap local,
    ZapProviderResolver resolver,
    int Function() routingGeneration,
    bool Function(String, String) isCurrentProfile,
    int generation,
    {required bool offThread}) async {
  try {
    if (generation != routingGeneration() ||
        !isCurrentProfile(local.recipient, local.profile.id)) {
      return null;
    }
    final provider = offThread
        ? await resolver.resolveWithValidityOffThread(
            profile: local.profile,
            recipientPubkey: local.recipient,
            isStillAllowed: () =>
                generation == routingGeneration() &&
                isCurrentProfile(local.recipient, local.profile.id))
        : await resolver.resolveWithValidity(
            profile: local.profile, recipientPubkey: local.recipient);
    if (provider == null ||
        provider.key != local.provider ||
        !resolver.isCurrent(provider) ||
        generation != routingGeneration() ||
        !isCurrentProfile(local.recipient, local.profile.id)) {
      return null;
    }
    return ZapValidationCandidate(
        receiptId: local.receiptId,
        requestId: local.requestId,
        invoiceFingerprint: local.invoiceFingerprint,
        targetId: local.targetId,
        recipientPubkey: local.recipient,
        senderPubkey: local.sender,
        providerPubkey: provider.key,
        providerResolution: provider,
        profileId: local.profile.id,
        routingGeneration: generation,
        network: local.network,
        paymentHash: local.paymentHash,
        amountMsats: local.amountMsats);
  } catch (_) {
    return null;
  }
}

bool _optionalKindMatches(NostrEvent event, int kind) {
  final tags =
      event.tags.where((tag) => tag.isNotEmpty && tag[0] == 'k').toList();
  return tags.isEmpty ||
      (tags.length == 1 &&
          tags.single.length >= 2 &&
          tags.single[1] == '$kind');
}

bool _optionalLnurlMatches(NostrEvent request, Uri expected) {
  final tags =
      request.tags.where((tag) => tag.isNotEmpty && tag[0] == 'lnurl').toList();
  if (tags.isEmpty) return true;
  if (tags.length != 1 ||
      tags.single.length < 2 ||
      tags.single[1].length > 2048) {
    return false;
  }
  final decoded = Nip19.decode(tags.single[1]);
  if (decoded.hrp != 'lnurl') return false;
  final bytes =
      Nip19.convertBits(data: decoded.words, from: 5, to: 8, pad: false);
  final url = utf8.decode(bytes, allowMalformed: false);
  return url == expected.toString();
}

bool _optionalPreimageMatches(NostrEvent receipt, String paymentHash) {
  final tags = receipt.tags
      .where((tag) => tag.isNotEmpty && tag[0] == 'preimage')
      .toList();
  if (tags.isEmpty) return true;
  if (tags.length != 1 ||
      tags.single.length < 2 ||
      !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(tags.single[1])) {
    return false;
  }
  final hash = sha256.convert(Nip19.hexToBytes(tags.single[1])).toString();
  return hash == paymentHash;
}
