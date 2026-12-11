import 'dart:async';
import 'dart:convert';

import '../nostr/nostr_event.dart';
import '../nostr/safe_json.dart';
import 'zap_invoice_preflight.dart';
import 'zap_outgoing_invoice_inspection.dart';
import 'zap_outgoing_request_inspection.dart';
import 'zap_provider_https.dart';
import 'zap_provider_resolver.dart';

/// Cooperative cancellation and worker-settlement tracker for one outgoing
/// invoice acquisition attempt. Cancelling aborts registered callback I/O,
/// while [settled] remains pending until every started operation finishes.
class ZapOutgoingAcquisitionControl {
  final Completer<void> _cancelled = Completer<void>();
  final List<void Function()> _cancelCallbacks = [];
  final List<Future<void>> _pending = [];
  int _unfinished = 0;
  bool _claimed = false;

  bool get isCancelled => _cancelled.isCompleted;

  bool get isSettled => _unfinished == 0;

  Future<void> get settled => Future.wait(_pending);

  void cancel() {
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
    final callbacks = List<void Function()>.of(_cancelCallbacks);
    _cancelCallbacks.clear();
    for (final callback in callbacks) {
      try {
        callback();
      } catch (_) {}
    }
  }

  bool _claim() {
    if (_claimed) return false;
    _claimed = true;
    return true;
  }

  void _onCancel(void Function() callback) {
    if (isCancelled) {
      try {
        callback();
      } catch (_) {}
      return;
    }
    _cancelCallbacks.add(callback);
  }

  Future<T?> _wait<T>(Future<T> future) {
    _unfinished++;
    final safe = future
        .then<T?>(
      (value) => value,
      onError: (Object _, StackTrace __) => null,
    )
        .whenComplete(() {
      _unfinished--;
    });
    _pending.add(safe.then<void>((_) {}));
    return Future.any<T?>([
      safe,
      _cancelled.future.then<T?>((_) => null),
    ]);
  }
}

/// Validated local + discovery + callback evidence for one outgoing kind-1 zap
/// invoice. Not payee authentication or send authorization: callers must still
/// reserve in the journal and recheck [isStillValid] synchronously right before
/// attempting NWC publication. Never log [invoice] or [requestInspection].
class OutgoingZapPreparedAttempt {
  const OutgoingZapPreparedAttempt._({
    required this.requestInspection,
    required this.providerResolution,
    required this.invoice,
    required this.invoiceInspection,
    required this.routingGeneration,
  });

  final OutgoingZapRequestInspection requestInspection;
  final ZapOutgoingProviderResolution providerResolution;
  final String invoice;
  final OutgoingZapInvoiceInspection invoiceInspection;
  final int routingGeneration;

  /// Synchronous point-of-use check for the post-EOSE NWC publication gate.
  bool isStillValid({
    required NostrEvent target,
    required NostrEvent recipientProfile,
    required NostrEvent zapRequest,
    required ZapProviderResolver resolver,
    required int currentRoutingGeneration,
    required bool isCallerCurrent,
    required DateTime now,
  }) {
    if (!isCallerCurrent ||
        currentRoutingGeneration != routingGeneration ||
        !resolver.isOutgoingCurrent(providerResolution) ||
        providerResolution.routingGeneration != routingGeneration ||
        providerResolution.profileId != requestInspection.profileId ||
        providerResolution.recipientPubkey !=
            requestInspection.recipientPubkey ||
        providerResolution.providerUri != requestInspection.providerUri ||
        !providerResolution.allowsAmountMsats(requestInspection.amountMsats)) {
      return false;
    }
    final req = inspectOutgoingZapRequest(
      target: target,
      recipientProfile: recipientProfile,
      zapRequest: zapRequest,
      expectedSenderPubkey: requestInspection.senderPubkey,
      expectedMsats: requestInspection.amountMsats,
      now: now,
    );
    final inv = inspectOutgoingZapInvoice(
      invoice: invoice,
      expectedMsats: requestInspection.amountMsats,
      requestJson: requestInspection.exactRequestJson,
      expectedNetwork: invoiceInspection.network,
      now: now,
    );
    return isCallerCurrent &&
        currentRoutingGeneration == routingGeneration &&
        resolver.isOutgoingCurrent(providerResolution) &&
        req != null &&
        inv != null &&
        req.exactRequestJson == requestInspection.exactRequestJson &&
        req.targetId == requestInspection.targetId &&
        req.recipientPubkey == requestInspection.recipientPubkey &&
        req.profileId == requestInspection.profileId &&
        req.senderPubkey == requestInspection.senderPubkey &&
        req.requestId == requestInspection.requestId &&
        req.amountMsats == requestInspection.amountMsats &&
        req.providerUri == requestInspection.providerUri &&
        inv.network == invoiceInspection.network &&
        inv.paymentHash == invoiceInspection.paymentHash;
  }
}

/// Acquires and validates one outgoing kind-1 note zap invoice through the
/// bounded provider resolver and pinned invoice callback transport.
///
/// Not wired to UI or NWC. Vetted cross-host HTTPS callbacks are allowed, with
/// DNS/IP pinning, TLS verification, no redirects, and Tor SOCKS routing
/// enforced by [callbackLookup]. Never logs request JSON, URLs, or invoices.
Future<OutgoingZapPreparedAttempt?> acquireOutgoingZapInvoice({
  required NostrEvent target,
  required NostrEvent recipientProfile,
  required NostrEvent zapRequest,
  required String expectedSenderPubkey,
  required int expectedMsats,
  required ZapInvoiceNetwork expectedNetwork,
  required ZapProviderResolver resolver,
  required ZapInvoiceCallbackLookup callbackLookup,
  required int Function() routingGeneration,
  required bool Function() isStillCurrent,
  DateTime Function()? clock,
  Duration callbackTimeout = const Duration(seconds: 8),
  ZapOutgoingAcquisitionControl? control,
}) async {
  final activeControl = control ?? ZapOutgoingAcquisitionControl();
  if (!activeControl._claim() ||
      activeControl.isCancelled ||
      callbackTimeout <= Duration.zero) {
    return null;
  }
  final readClock = clock ?? DateTime.now;
  final initialGeneration = routingGeneration();
  bool allowed() =>
      !activeControl.isCancelled &&
      routingGeneration() == initialGeneration &&
      isStillCurrent();

  NostrEvent? copyEvent(NostrEvent event) {
    try {
      return NostrEvent.fromJsonVerified(
        jsonDecode(jsonEncode(event.toJson())) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  final targetSnapshot = copyEvent(target);
  final profileSnapshot = copyEvent(recipientProfile);
  final requestSnapshot = copyEvent(zapRequest);
  if (targetSnapshot == null ||
      profileSnapshot == null ||
      requestSnapshot == null ||
      !allowed()) {
    return null;
  }

  try {
    final requestEvidence = inspectOutgoingZapRequest(
      target: targetSnapshot,
      recipientProfile: profileSnapshot,
      zapRequest: requestSnapshot,
      expectedSenderPubkey: expectedSenderPubkey,
      expectedMsats: expectedMsats,
      now: readClock(),
    );
    if (requestEvidence == null || !allowed()) {
      return null;
    }

    final resolution = await activeControl._wait(
      resolver.resolveOutgoingWithValidity(
        profile: profileSnapshot,
        recipientPubkey: requestEvidence.recipientPubkey,
      ),
    );
    if (resolution == null ||
        !allowed() ||
        !resolver.isOutgoingCurrent(resolution) ||
        resolution.routingGeneration != initialGeneration ||
        resolution.profileId != requestEvidence.profileId ||
        resolution.recipientPubkey != requestEvidence.recipientPubkey ||
        resolution.providerUri != requestEvidence.providerUri ||
        !resolution.allowsAmountMsats(expectedMsats) ||
        !isSafeZapInvoiceCallbackUri(resolution.callbackUri)) {
      return null;
    }

    final builtCallback = buildZapInvoiceCallbackUri(
      callback: resolution.callbackUri,
      amountMsats: expectedMsats,
      requestJson: requestEvidence.exactRequestJson,
    );
    if (builtCallback.queryParameters['amount'] != '$expectedMsats' ||
        builtCallback.queryParameters['nostr'] !=
            requestEvidence.exactRequestJson ||
        !allowed()) {
      return null;
    }

    final callbackOp = callbackLookup.startInvoiceCallback(
      callback: resolution.callbackUri,
      amountMsats: expectedMsats,
      requestJson: requestEvidence.exactRequestJson,
    );
    activeControl._onCancel(callbackOp.cancel);
    final callbackTimer = Timer(callbackTimeout, () {
      try {
        callbackOp.cancel();
      } catch (_) {}
    });
    ZapProviderLookupResponse? callbackResponse;
    try {
      callbackResponse = await activeControl._wait(callbackOp.result);
    } finally {
      callbackTimer.cancel();
    }

    if (callbackResponse == null ||
        !allowed() ||
        !resolver.isOutgoingCurrent(resolution) ||
        callbackResponse.statusCode != 200 ||
        callbackResponse.body.length > 16384 ||
        utf8.encode(callbackResponse.body).length > 16384) {
      return null;
    }

    final data = safeJsonDecode(callbackResponse.body, maxLength: 16384);
    if (data is! Map<String, dynamic>) {
      return null;
    }
    if (data.containsKey('status')) {
      final status = data['status'];
      if (status is! String || status.toUpperCase() != 'OK') {
        return null;
      }
    }
    final pr = data['pr'];
    if (pr is! String ||
        pr.isEmpty ||
        pr.length > 4096 ||
        pr != pr.trim() ||
        pr.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      return null;
    }

    final invoiceEvidence = inspectOutgoingZapInvoice(
      invoice: pr,
      expectedMsats: expectedMsats,
      requestJson: requestEvidence.exactRequestJson,
      expectedNetwork: expectedNetwork,
      now: readClock(),
    );
    if (invoiceEvidence == null ||
        !allowed() ||
        !resolver.isOutgoingCurrent(resolution)) {
      return null;
    }

    final prepared = OutgoingZapPreparedAttempt._(
      requestInspection: requestEvidence,
      providerResolution: resolution,
      invoice: pr,
      invoiceInspection: invoiceEvidence,
      routingGeneration: initialGeneration,
    );
    if (!prepared.isStillValid(
      target: targetSnapshot,
      recipientProfile: profileSnapshot,
      zapRequest: requestSnapshot,
      resolver: resolver,
      currentRoutingGeneration: routingGeneration(),
      isCallerCurrent: allowed(),
      now: readClock(),
    )) {
      return null;
    }
    return prepared;
  } catch (_) {
    return null;
  }
}
