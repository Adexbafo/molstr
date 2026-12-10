import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'zap_validation_candidate.dart';

/// Shared equivalence policy for isolated replay experiments. A fingerprint is
/// not authenticated evidence or a payment proof and cannot restore a total.
String zapReplayFingerprint(ZapValidationCandidate c) => sha256
    .convert(utf8.encode(jsonEncode([
      c.network.name,
      c.paymentHash,
      c.targetId,
      c.recipientPubkey,
      c.senderPubkey,
      c.requestId,
      c.invoiceFingerprint,
      c.amountMsats,
      c.providerPubkey,
      c.profileId,
    ])))
    .toString();
