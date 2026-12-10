import 'dart:convert';

import '../nostr/nostr_event.dart';
import 'zap_provider_resolver.dart';

/// A bounded local snapshot of an outgoing request and its observed target.
///
/// This is NOT permission to fetch, display an invoice, or pay. It does not
/// establish the globally latest profile, the identity behind a Lightning
/// address, the server, invoice, payee, wallet, routing, or a payment. The
/// serialized request can include a comment and other sensitive metadata;
/// never log it. This type is not wired to the production UI or NWC.
class OutgoingZapRequestInspection {
  const OutgoingZapRequestInspection._({
    required this.targetId,
    required this.recipientPubkey,
    required this.profileId,
    required this.senderPubkey,
    required this.requestId,
    required this.amountMsats,
    required this.providerUri,
    required this.exactRequestJson,
  });

  final String targetId;
  final String recipientPubkey;
  final String profileId;
  final String senderPubkey;
  final String requestId;
  final int amountMsats;
  final Uri providerUri;
  final String exactRequestJson;
}

/// Inspects one kind-1 note zap against supplied signed snapshots.
///
/// The caller must independently know the current sender and newest observed
/// recipient profile and recheck both, plus routing and expiry, at every use.
/// Relays can hide newer profiles. This function is synchronous; a future
/// integration must bound work and avoid verifying batches on the UI isolate.
/// Optional `P`, `lnurl`, `k`, addressable, split and profile zaps are rejected
/// for now rather than guessing their semantics. Null means unavailable, not a
/// negative payment result. This function does not perform network requests.
OutgoingZapRequestInspection? inspectOutgoingZapRequest({
  required NostrEvent target,
  required NostrEvent recipientProfile,
  required NostrEvent zapRequest,
  required String expectedSenderPubkey,
  required int expectedMsats,
  required DateTime now,
}) {
  try {
    final sender = expectedSenderPubkey.toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sender) ||
        expectedMsats <= 0 ||
        expectedMsats > 2100000000000000000 ||
        !_bounded(target, maxContent: 96000) ||
        !_bounded(recipientProfile, maxContent: 16384) ||
        !_bounded(zapRequest, maxContent: 8192)) {
      return null;
    }
    // Make independent tag copies and reverify; input tag lists are mutable.
    final note = NostrEvent.fromJsonVerified(target.toJson());
    final profile = NostrEvent.fromJsonVerified(recipientProfile.toJson());
    final request = NostrEvent.fromJsonVerified(zapRequest.toJson());
    final time = now.millisecondsSinceEpoch ~/ 1000;
    if (note == null ||
        profile == null ||
        request == null ||
        time < 0 ||
        note.createdAt < 0 ||
        profile.createdAt < 0 ||
        request.createdAt < 0 ||
        note.createdAt > time + 60 ||
        profile.createdAt > time + 60 ||
        request.createdAt > time + 60 ||
        request.createdAt < time - 600 ||
        note.kind != 1 ||
        profile.kind != 0 ||
        request.kind != 9734 ||
        profile.pubkey != note.pubkey ||
        request.pubkey != sender ||
        note.tags.any((tag) => tag.isNotEmpty && tag[0] == 'zap') ||
        request.tags.any((tag) =>
            tag.isNotEmpty &&
            const {'a', 'P', 'lnurl', 'k', 'zap'}.contains(tag[0])) ||
        _one(request.tags, 'p') != note.pubkey ||
        _one(request.tags, 'e') != note.id ||
        _one(request.tags, 'amount') != expectedMsats.toString()) {
      return null;
    }
    final providerUri = zapProviderUriFromProfile(profile);
    if (providerUri == null) return null;
    final exactRequestJson = jsonEncode(request.toJson());
    if (exactRequestJson.length > 16384 ||
        utf8.encode(exactRequestJson).length > 16384) {
      return null;
    }
    return OutgoingZapRequestInspection._(
      targetId: note.id,
      recipientPubkey: note.pubkey,
      profileId: profile.id,
      senderPubkey: request.pubkey,
      requestId: request.id,
      amountMsats: expectedMsats,
      providerUri: providerUri,
      exactRequestJson: exactRequestJson,
    );
  } catch (_) {
    return null;
  }
}

bool _bounded(NostrEvent event, {required int maxContent}) {
  if (event.id.length != 64 ||
      event.pubkey.length != 64 ||
      event.sig.length != 128 ||
      event.content.length > maxContent ||
      event.tags.length > 128) {
    return false;
  }
  var length = 0;
  for (final tag in event.tags) {
    if (tag.length > 16) return false;
    for (final value in tag) {
      length += value.length;
      if (value.length > 2048 || length > 32768) return false;
    }
  }
  return true;
}

String? _one(List<List<String>> tags, String name) {
  final matching = tags.where((tag) => tag.isNotEmpty && tag[0] == name);
  if (matching.length != 1 || matching.single.length != 2) return null;
  return matching.single[1];
}
