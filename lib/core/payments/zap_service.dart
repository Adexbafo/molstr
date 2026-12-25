import 'dart:async';
import 'dart:convert';

import '../network/tor_proxy_service.dart';
import '../nostr/nostr_event.dart';
import '../nostr/relay_service.dart';
import '../nostr/safe_json.dart';
import 'lnurl.dart';
import 'zap_invoice_preflight.dart';
import 'zap_outgoing_invoice_inspection.dart';
import 'zap_provider_https.dart';
import 'zap_provider_resolver.dart';

final _hex64Lower = RegExp(r'^[0-9a-f]{64}$');
final _hex64Any = RegExp(r'^[0-9a-fA-F]{64}$');
final _bech32Lower = RegExp(r'^ln(bcrt|tbs|bc|tb)[0-9a-z]+$');
final _bech32Upper = RegExp(r'^LN(BCRT|TBS|BC|TB)[0-9A-Z]+$');
const int _maxZapMsats = 2100000000000000000;

bool _isSafePublicWssRelayHint(String candidate) {
  try {
    final normalized = RelayService.normalizeRelayUrl(candidate);
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.scheme != 'wss' ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        host.length > 253 ||
        host == 'localhost' ||
        host == 'home.arpa' ||
        host.endsWith('.local') ||
        host.endsWith('.localhost') ||
        host.endsWith('.internal') ||
        host.endsWith('.onion') ||
        !RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
            .hasMatch(host)) {
      return false;
    }
    return true;
  } catch (_) {
    return false;
  }
}

List<List<String>> buildZapRequestTags({
  required String recipientPubkeyHex,
  required int amountMsats,
  required List<String> relays,
  String? eventId,
}) {
  final pubkey = recipientPubkeyHex.trim().toLowerCase();
  if (!_hex64Lower.hasMatch(pubkey)) {
    throw const FormatException('Invalid recipient key.');
  }
  if (amountMsats <= 0 || amountMsats > _maxZapMsats) {
    throw const FormatException('Amount must be greater than zero.');
  }
  String? normalizedEventId;
  if (eventId != null) {
    final e = eventId.trim().toLowerCase();
    if (!_hex64Lower.hasMatch(e)) {
      throw const FormatException('Invalid event id.');
    }
    normalizedEventId = e;
  }
  final cleanRelays = <String>[];
  for (final raw in relays) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !_isSafePublicWssRelayHint(trimmed)) {
      continue;
    }
    final normalized = RelayService.normalizeRelayUrl(trimmed);
    if (!cleanRelays.contains(normalized)) {
      cleanRelays.add(normalized);
      if (cleanRelays.length >= 5) break;
    }
  }
  return [
    ['p', pubkey],
    if (cleanRelays.isNotEmpty) ['relays', ...cleanRelays],
    ['amount', amountMsats.toString()],
    if (normalizedEventId != null) ['e', normalizedEventId],
  ];
}

bool _boundedEvent(NostrEvent event, {required int maxContent}) {
  if (event.id.length != 64 ||
      event.pubkey.length != 64 ||
      event.sig.length != 128 ||
      event.content.length > maxContent ||
      event.tags.length > 128) {
    return false;
  }
  var total = 0;
  for (final tag in event.tags) {
    if (tag.isEmpty || tag.length > 16) return false;
    for (final value in tag) {
      total += value.length;
      if (value.length > 2048 || total > 32768) return false;
    }
  }
  return true;
}

/// Requests and verifies an outgoing zap invoice over the pinned
/// [callbackLookup] transport.
///
/// Validates LNURL parameters and callback URL shape, snapshots and reverifies
/// the signed kind-9734 [zapRequest], executes the callback without redirects
/// or general-HTTP SSRF exposure, and runs [inspectOutgoingZapInvoice] (exact
/// millisatoshi amount, [expectedNetwork], expiry, SHA-256 `description_hash`
/// commitment to the exact sent request bytes, and native BOLT11 signature).
/// Never authorizes automatic NWC payment and never logs request JSON, URLs,
/// or invoices.
Future<String> fetchZapInvoice({
  required LnurlPayParams params,
  required NostrEvent zapRequest,
  required int amountMsats,
  required ZapInvoiceCallbackLookup callbackLookup,
  ZapInvoiceNetwork expectedNetwork = ZapInvoiceNetwork.bitcoin,
  String? expectedSenderPubkey,
  String? expectedRecipientPubkey,
  String? expectedEventId,
  bool enforceExpectedEventBinding = false,
  DateTime Function()? clock,
  Duration timeout = const Duration(seconds: 25),
  ZapExternalRequestControl? control,
}) async {
  if (timeout <= Duration.zero) {
    throw const FormatException('Invalid invoice request timeout.');
  }
  if (!params.allowsNostr ||
      params.nostrPubkey == null ||
      !_hex64Any.hasMatch(params.nostrPubkey!)) {
    throw const FormatException(
      'This Lightning address does not support Nostr zaps.',
    );
  }
  validateAmountMsats(amountMsats, params);

  final callbackUri = Uri.tryParse(params.callback);
  if (callbackUri == null || !isSafeZapInvoiceCallbackUri(callbackUri)) {
    throw const FormatException('Unsafe LNURL callback URL.');
  }

  final readClock = clock ?? DateTime.now;
  final now = readClock();
  final nowSec = now.millisecondsSinceEpoch ~/ 1000;

  if (!_boundedEvent(zapRequest, maxContent: 8192)) {
    throw const FormatException('Invalid zap request.');
  }
  final verifiedRequest = NostrEvent.fromJsonVerified(zapRequest.toJson());
  if (verifiedRequest == null ||
      verifiedRequest.kind != 9734 ||
      verifiedRequest.createdAt < 0 ||
      verifiedRequest.createdAt > nowSec + 60 ||
      verifiedRequest.createdAt < nowSec - 600) {
    throw const FormatException('Invalid zap request.');
  }
  if (expectedSenderPubkey != null &&
      verifiedRequest.pubkey.toLowerCase() !=
          expectedSenderPubkey.trim().toLowerCase()) {
    throw const FormatException('Zap request signer changed.');
  }
  if (verifiedRequest.tags.any(
    (tag) => tag.isNotEmpty && (tag[0] == 'zap' || tag[0] == 'a'),
  )) {
    throw const FormatException('Unsupported zap request tags.');
  }

  final pTags = verifiedRequest.tags.where((t) => t[0] == 'p').toList();
  final amountTags =
      verifiedRequest.tags.where((t) => t[0] == 'amount').toList();
  final eTags = verifiedRequest.tags.where((t) => t[0] == 'e').toList();
  if (pTags.length != 1 ||
      pTags.single.length < 2 ||
      !_hex64Lower.hasMatch(pTags.single[1]) ||
      amountTags.length != 1 ||
      amountTags.single.length != 2 ||
      amountTags.single[1] != amountMsats.toString() ||
      eTags.length > 1 ||
      (eTags.length == 1 &&
          (eTags.single.length < 2 ||
              !_hex64Lower.hasMatch(eTags.single[1])))) {
    throw const FormatException('Invalid zap request.');
  }
  if (expectedRecipientPubkey != null &&
      pTags.single[1] != expectedRecipientPubkey.trim().toLowerCase()) {
    throw const FormatException('Zap request recipient mismatch.');
  }
  if (enforceExpectedEventBinding) {
    if (expectedEventId == null) {
      if (eTags.isNotEmpty) {
        throw const FormatException('Unexpected event tag on profile zap.');
      }
    } else if (eTags.length != 1 ||
        eTags.single[1] != expectedEventId.trim().toLowerCase()) {
      throw const FormatException('Zap request target note mismatch.');
    }
  }

  final requestJson = jsonEncode(verifiedRequest.toJson());
  if (requestJson.isEmpty ||
      requestJson.length > 16384 ||
      utf8.encode(requestJson).length > 16384) {
    throw const FormatException('Zap request is too large.');
  }
  final builtUri = buildZapInvoiceCallbackUri(
    callback: callbackUri,
    amountMsats: amountMsats,
    requestJson: requestJson,
  );
  if (builtUri.queryParameters['amount'] != amountMsats.toString() ||
      builtUri.queryParameters['nostr'] != requestJson) {
    throw const FormatException('Invalid invoice callback request.');
  }

  final activeControl = control ?? ZapExternalRequestControl();
  if (activeControl.isCancelled) {
    throw const FormatException('Zap request cancelled.');
  }

  var timedOut = false;
  final op = callbackLookup.startInvoiceCallback(
    callback: callbackUri,
    amountMsats: amountMsats,
    requestJson: requestJson,
  );
  activeControl.onCancel(op.cancel);
  final timer = Timer(timeout, () {
    timedOut = true;
    try {
      op.cancel();
    } catch (_) {}
  });

  ZapProviderLookupResponse? res;
  try {
    res = await activeControl.wait(op.result);
  } on FormatException {
    rethrow;
  } catch (_) {
    if (timedOut) {
      throw const FormatException('Invoice request timed out.');
    }
    if (activeControl.isCancelled) {
      throw const FormatException('Zap request cancelled.');
    }
    throw const FormatException('Could not securely request invoice.');
  } finally {
    timer.cancel();
  }

  if (res == null) {
    if (timedOut) {
      throw const FormatException('Invoice request timed out.');
    }
    throw const FormatException('Zap request cancelled.');
  }
  if (res.statusCode != 200) {
    throw FormatException('Invoice request failed (${res.statusCode}).');
  }
  if (res.body.isEmpty ||
      res.body.length > 16384 ||
      utf8.encode(res.body).length > 16384) {
    throw const FormatException('Invalid invoice response.');
  }

  final Object? data;
  try {
    data = safeJsonDecode(res.body, maxLength: 16384);
  } catch (_) {
    throw const FormatException('Invalid invoice response.');
  }
  if (data is! Map<String, dynamic>) {
    throw const FormatException('Invalid invoice response.');
  }
  if (data.containsKey('status')) {
    final status = data['status'];
    if (status is! String || status.trim().toUpperCase() != 'OK') {
      throw const FormatException(
          'Lightning provider refused invoice request.');
    }
  }
  final pr = data['pr'];
  if (pr is! String || pr.isEmpty || pr.length > 4096) {
    throw const FormatException('LNURL server did not return an invoice.');
  }
  if (!_bech32Lower.hasMatch(pr) && !_bech32Upper.hasMatch(pr)) {
    throw const FormatException('Invalid Lightning invoice format.');
  }
  final normalizedInvoice = pr.toLowerCase();

  final inspection = inspectOutgoingZapInvoice(
    invoice: normalizedInvoice,
    expectedMsats: amountMsats,
    requestJson: requestJson,
    expectedNetwork: expectedNetwork,
    now: readClock(),
  );
  if (inspection == null || inspection.network != expectedNetwork) {
    throw const FormatException(
      'Returned invoice failed signature, network, amount, expiry, or request-commitment verification.',
    );
  }
  return normalizedInvoice;
}

class ExternalWalletZapQuote {
  const ExternalWalletZapQuote({
    required this.invoice,
    required this.commitmentKind,
  });

  final String invoice;
  final ExternalZapCommitmentKind commitmentKind;
}

Future<ExternalWalletZapQuote> _fetchExternalWalletZapQuote({
  required LnurlPayParams params,
  required NostrEvent zapRequest,
  required int amountMsats,
  required ZapInvoiceCallbackLookup callbackLookup,
  required ZapInvoiceNetwork expectedNetwork,
  required String expectedSenderPubkey,
  required String expectedRecipientPubkey,
  required String? expectedEventId,
  required DateTime Function() clock,
  required ZapExternalRequestControl control,
  Duration timeout = const Duration(seconds: 25),
}) async {
  validateAmountMsats(amountMsats, params);

  final callbackUri = Uri.tryParse(params.callback);
  if (callbackUri == null || !isSafeZapInvoiceCallbackUri(callbackUri)) {
    throw const FormatException('Unsafe LNURL callback URL.');
  }

  final now = clock();
  final nowSec = now.millisecondsSinceEpoch ~/ 1000;
  if (!_boundedEvent(zapRequest, maxContent: 8192)) {
    throw const FormatException('Invalid zap request.');
  }
  final verifiedRequest = NostrEvent.fromJsonVerified(zapRequest.toJson());
  if (verifiedRequest == null ||
      verifiedRequest.kind != 9734 ||
      verifiedRequest.createdAt < 0 ||
      verifiedRequest.createdAt > nowSec + 60 ||
      verifiedRequest.createdAt < nowSec - 600) {
    throw const FormatException('Invalid zap request.');
  }
  if (verifiedRequest.pubkey.toLowerCase() !=
      expectedSenderPubkey.trim().toLowerCase()) {
    throw const FormatException('Zap request signer changed.');
  }
  if (verifiedRequest.tags.any(
    (tag) => tag.isNotEmpty && (tag[0] == 'zap' || tag[0] == 'a'),
  )) {
    throw const FormatException('Unsupported zap request tags.');
  }

  final pTags = verifiedRequest.tags.where((t) => t[0] == 'p').toList();
  final amountTags =
      verifiedRequest.tags.where((t) => t[0] == 'amount').toList();
  final eTags = verifiedRequest.tags.where((t) => t[0] == 'e').toList();
  if (pTags.length != 1 ||
      pTags.single.length < 2 ||
      !_hex64Lower.hasMatch(pTags.single[1]) ||
      amountTags.length != 1 ||
      amountTags.single.length != 2 ||
      amountTags.single[1] != amountMsats.toString() ||
      eTags.length > 1 ||
      (eTags.length == 1 &&
          (eTags.single.length < 2 ||
              !_hex64Lower.hasMatch(eTags.single[1])))) {
    throw const FormatException('Invalid zap request.');
  }
  if (pTags.single[1] != expectedRecipientPubkey.trim().toLowerCase()) {
    throw const FormatException('Zap request recipient mismatch.');
  }
  if (expectedEventId == null) {
    if (eTags.isNotEmpty) {
      throw const FormatException('Unexpected event tag on profile zap.');
    }
  } else if (eTags.length != 1 ||
      eTags.single[1] != expectedEventId.trim().toLowerCase()) {
    throw const FormatException('Zap request target note mismatch.');
  }

  final requestJson = jsonEncode(verifiedRequest.toJson());
  if (requestJson.isEmpty ||
      requestJson.length > 16384 ||
      utf8.encode(requestJson).length > 16384) {
    throw const FormatException('Zap request is too large.');
  }
  final builtUri = buildZapInvoiceCallbackUri(
    callback: callbackUri,
    amountMsats: amountMsats,
    requestJson: requestJson,
  );
  if (builtUri.queryParameters['amount'] != amountMsats.toString() ||
      builtUri.queryParameters['nostr'] != requestJson) {
    throw const FormatException('Invalid invoice callback request.');
  }
  if (control.isCancelled) {
    throw const FormatException('Zap request cancelled.');
  }

  var timedOut = false;
  final op = callbackLookup.startInvoiceCallback(
    callback: callbackUri,
    amountMsats: amountMsats,
    requestJson: requestJson,
  );
  control.onCancel(op.cancel);
  final timer = Timer(timeout, () {
    timedOut = true;
    try {
      op.cancel();
    } catch (_) {}
  });

  ZapProviderLookupResponse? res;
  try {
    res = await control.wait(op.result);
  } on FormatException {
    rethrow;
  } catch (_) {
    if (timedOut) {
      throw const FormatException('Invoice request timed out.');
    }
    if (control.isCancelled) {
      throw const FormatException('Zap request cancelled.');
    }
    throw const FormatException('Could not securely request invoice.');
  } finally {
    timer.cancel();
  }

  return _parseAndInspectExternalCallbackResponse(
    res: res,
    timedOut: timedOut,
    amountMsats: amountMsats,
    expectedNetwork: expectedNetwork,
    requestJson: requestJson,
    clock: clock,
  );
}

Future<ExternalWalletZapQuote> _fetchStandardLnurlQuote({
  required LnurlPayParams params,
  required int amountMsats,
  required String comment,
  required ZapProviderHttpsLookup httpsLookup,
  required ZapInvoiceNetwork expectedNetwork,
  required DateTime Function() clock,
  required ZapExternalRequestControl control,
  Duration timeout = const Duration(seconds: 25),
}) async {
  validateAmountMsats(amountMsats, params);
  final callbackUri = Uri.tryParse(params.callback);
  if (callbackUri == null || !isSafeZapInvoiceCallbackUri(callbackUri)) {
    throw const FormatException('Unsafe LNURL callback URL.');
  }
  final allowedComment = params.commentAllowed > 0 &&
          comment.isNotEmpty &&
          comment.length <= params.commentAllowed
      ? comment
      : null;

  var timedOut = false;
  final op = httpsLookup.startStandardLnurlCallback(
    callback: callbackUri,
    amountMsats: amountMsats,
    comment: allowedComment,
  );
  control.onCancel(op.cancel);
  final timer = Timer(timeout, () {
    timedOut = true;
    try {
      op.cancel();
    } catch (_) {}
  });

  ZapProviderLookupResponse? res;
  try {
    res = await control.wait(op.result);
  } on FormatException {
    rethrow;
  } catch (_) {
    if (timedOut) {
      throw const FormatException('Invoice request timed out.');
    }
    if (control.isCancelled) {
      throw const FormatException('Zap request cancelled.');
    }
    throw const FormatException('Could not securely request invoice.');
  } finally {
    timer.cancel();
  }

  return _parseAndInspectExternalCallbackResponse(
    res: res,
    timedOut: timedOut,
    amountMsats: amountMsats,
    expectedNetwork: expectedNetwork,
    requestJson: null,
    clock: clock,
  );
}

ExternalWalletZapQuote _parseAndInspectExternalCallbackResponse({
  required ZapProviderLookupResponse? res,
  required bool timedOut,
  required int amountMsats,
  required ZapInvoiceNetwork expectedNetwork,
  required String? requestJson,
  required DateTime Function() clock,
}) {
  if (res == null) {
    if (timedOut) {
      throw const FormatException('Invoice request timed out.');
    }
    throw const FormatException('Zap request cancelled.');
  }
  if (res.statusCode != 200) {
    throw FormatException('Invoice request failed (${res.statusCode}).');
  }
  if (res.body.isEmpty ||
      res.body.length > 16384 ||
      utf8.encode(res.body).length > 16384) {
    throw const FormatException('Invalid invoice response.');
  }

  final Object? data;
  try {
    data = safeJsonDecode(res.body, maxLength: 16384);
  } catch (_) {
    throw const FormatException('Invalid invoice response.');
  }
  if (data is! Map<String, dynamic>) {
    throw const FormatException('Invalid invoice response.');
  }
  if (data.containsKey('status')) {
    final status = data['status'];
    if (status is! String || status.trim().toUpperCase() != 'OK') {
      throw const FormatException(
          'Lightning provider refused invoice request.');
    }
  }
  final pr = data['pr'];
  if (pr is! String || pr.isEmpty || pr.length > 4096) {
    throw const FormatException('LNURL server did not return an invoice.');
  }
  if (!_bech32Lower.hasMatch(pr) && !_bech32Upper.hasMatch(pr)) {
    throw const FormatException('Invalid Lightning invoice format.');
  }
  final normalizedInvoice = pr.toLowerCase();

  final inspection = inspectExternalWalletZapInvoice(
    invoice: normalizedInvoice,
    expectedMsats: amountMsats,
    expectedNetwork: expectedNetwork,
    requestJson: requestJson,
    now: clock(),
  );
  if (inspection == null || inspection.network != expectedNetwork) {
    throw const FormatException(
      'Returned invoice failed signature, network, amount, or expiry verification.',
    );
  }
  return ExternalWalletZapQuote(
    invoice: normalizedInvoice,
    commitmentKind: inspection.commitmentKind,
  );
}

enum ExternalZapProgressStage {
  resolvingAddress,
  signingRequest,
  requestingInvoice
}

/// Executes a single external-wallet invoice acquisition with pinned HTTPS /
/// active Tor routing, signer/recipient/note binding, route-generation
/// continuity across external signing, and full BOLT11 verification.
///
/// Connected-wallet NWC payments remain disabled; this helper never submits
/// an invoice to a connected wallet.
Future<ExternalWalletZapQuote> acquireExternalWalletZapQuote({
  required int sats,
  required String comment,
  required String recipientLud16,
  required String recipientPubkeyHex,
  required NostrEvent? noteEvent,
  required List<String> relays,
  required Future<String?> Function() readActiveSenderPubkey,
  required Future<NostrEvent> Function({
    required String content,
    required List<List<String>> tags,
  }) signZapRequest,
  TorProxyService? routing,
  ZapProviderLookup? discoveryLookupOverride,
  ZapInvoiceCallbackLookup? callbackLookupOverride,
  int Function()? routingGenerationOverride,
  bool Function()? isRouteReadyOverride,
  DateTime Function()? clock,
  ZapInvoiceNetwork expectedNetwork = ZapInvoiceNetwork.bitcoin,
  ZapExternalRequestControl? control,
  void Function(ExternalZapProgressStage stage)? onStageChanged,
}) async {
  final activeControl = control ?? ZapExternalRequestControl();
  if (activeControl.isCancelled) {
    throw const FormatException('Zap request cancelled.');
  }

  final usingOverrides =
      discoveryLookupOverride != null || callbackLookupOverride != null;
  if (usingOverrides &&
      (discoveryLookupOverride == null || callbackLookupOverride == null)) {
    throw const FormatException('Incomplete transport configuration.');
  }
  if (!usingOverrides && routing == null) {
    throw const FormatException('Secure network routing is unavailable.');
  }

  final isRouteReady =
      isRouteReadyOverride ?? (() => routing != null && routing.isInstalled);
  final readGeneration =
      routingGenerationOverride ?? (() => routing!.routingGeneration);

  if (!isRouteReady()) {
    throw const FormatException('Secure network routing is unavailable.');
  }
  final initialGeneration = readGeneration();
  void ensureCurrent() {
    if (activeControl.isCancelled) {
      throw const FormatException('Zap request cancelled.');
    }
    if (!isRouteReady() || readGeneration() != initialGeneration) {
      throw const FormatException(
        'Network routing changed during the zap request. Please try again.',
      );
    }
  }

  void Function()? routingListener;
  if (routing != null) {
    routingListener = activeControl.cancel;
    routing.addRoutingListener(routingListener);
  }

  try {
    final amountMsats = satsToMsats(sats);
    final address = LightningAddress.parse(recipientLud16);
    final recipientPubkey = recipientPubkeyHex.trim().toLowerCase();
    if (!_hex64Lower.hasMatch(recipientPubkey)) {
      throw const FormatException('Invalid recipient key.');
    }

    String? verifiedNoteId;
    if (noteEvent != null) {
      if (!_boundedEvent(noteEvent, maxContent: 96000)) {
        throw const FormatException('Invalid target note.');
      }
      final verifiedNote = NostrEvent.fromJsonVerified(noteEvent.toJson());
      if (verifiedNote == null ||
          verifiedNote.pubkey.toLowerCase() != recipientPubkey ||
          verifiedNote.tags.any((tag) => tag.isNotEmpty && tag[0] == 'zap')) {
        throw const FormatException('Invalid or unsupported target note.');
      }
      verifiedNoteId = verifiedNote.id.toLowerCase();
    }

    final initialSenderRaw = await readActiveSenderPubkey();
    final initialSender = initialSenderRaw?.trim().toLowerCase();
    if (initialSender == null || !_hex64Lower.hasMatch(initialSender)) {
      throw const FormatException('Connect a key in Profile to zap.');
    }
    ensureCurrent();

    late final ZapProviderLookup discoveryLookup;
    late final ZapInvoiceCallbackLookup callbackLookup;
    ZapProviderHttpsLookup? pinnedHttpsLookup;
    if (usingOverrides) {
      discoveryLookup = discoveryLookupOverride!;
      callbackLookup = callbackLookupOverride!;
      if (callbackLookup is ZapProviderHttpsLookup) {
        pinnedHttpsLookup = callbackLookup;
      }
    } else {
      final pinned = ZapProviderHttpsLookup(routing: routing!);
      discoveryLookup = pinned;
      callbackLookup = pinned;
      pinnedHttpsLookup = pinned;
    }

    onStageChanged?.call(ExternalZapProgressStage.resolvingAddress);
    final params = await fetchLnurlPayParams(
      address,
      lookup: discoveryLookup,
      control: activeControl,
    );
    validateAmountMsats(amountMsats, params);
    ensureCurrent();

    final trimmedComment = comment.trim();
    if (trimmedComment.length > 560) {
      throw const FormatException('Zap comment is too long.');
    }
    final readClock = clock ?? DateTime.now;

    if (params.nostrPubkey != null &&
        !_hex64Any.hasMatch(params.nostrPubkey!)) {
      throw const FormatException('Invalid LNURL nostrPubkey.');
    }
    final supportsNostrZap = params.allowsNostr;
    if (!supportsNostrZap) {
      if (pinnedHttpsLookup == null) {
        throw const FormatException(
          'This Lightning address does not support Nostr zaps.',
        );
      }
      onStageChanged?.call(ExternalZapProgressStage.requestingInvoice);
      final quote = await _fetchStandardLnurlQuote(
        params: params,
        amountMsats: amountMsats,
        comment: trimmedComment,
        httpsLookup: pinnedHttpsLookup,
        expectedNetwork: expectedNetwork,
        clock: readClock,
        control: activeControl,
      );
      ensureCurrent();
      final rechecked = inspectExternalWalletZapInvoice(
        invoice: quote.invoice,
        expectedMsats: amountMsats,
        expectedNetwork: expectedNetwork,
        requestJson: null,
        now: readClock(),
      );
      if (rechecked == null || rechecked.network != expectedNetwork) {
        throw const FormatException('Invoice expired or failed verification.');
      }
      return quote;
    }

    onStageChanged?.call(ExternalZapProgressStage.signingRequest);
    final tags = buildZapRequestTags(
      recipientPubkeyHex: recipientPubkey,
      amountMsats: amountMsats,
      relays: relays,
      eventId: verifiedNoteId,
    );

    final zapRequest = await signZapRequest(
      content: trimmedComment,
      tags: tags,
    );
    ensureCurrent();

    final postSignSenderRaw = await readActiveSenderPubkey();
    // The account read can itself yield through a route change or cancellation.
    // Gate the callback stage before handing signed data to a provider.
    ensureCurrent();
    final postSignSender = postSignSenderRaw?.trim().toLowerCase();
    if (postSignSender != initialSender ||
        zapRequest.pubkey.toLowerCase() != initialSender) {
      throw const FormatException(
        'Active Nostr identity changed while signing. Please try again.',
      );
    }

    onStageChanged?.call(ExternalZapProgressStage.requestingInvoice);
    final quote = await _fetchExternalWalletZapQuote(
      params: params,
      zapRequest: zapRequest,
      amountMsats: amountMsats,
      callbackLookup: callbackLookup,
      expectedNetwork: expectedNetwork,
      expectedSenderPubkey: initialSender,
      expectedRecipientPubkey: recipientPubkey,
      expectedEventId: verifiedNoteId,
      clock: readClock,
      control: activeControl,
    );
    ensureCurrent();

    // Final synchronous recheck right before returning to UI.
    final requestJson = jsonEncode(zapRequest.toJson());
    final rechecked = inspectExternalWalletZapInvoice(
      invoice: quote.invoice,
      expectedMsats: amountMsats,
      expectedNetwork: expectedNetwork,
      requestJson: requestJson,
      now: readClock(),
    );
    if (rechecked == null || rechecked.network != expectedNetwork) {
      throw const FormatException('Invoice expired or failed verification.');
    }
    return quote;
  } finally {
    if (routing != null && routingListener != null) {
      routing.removeRoutingListener(routingListener);
    }
  }
}

Future<String> acquireExternalWalletZapInvoice({
  required int sats,
  required String comment,
  required String recipientLud16,
  required String recipientPubkeyHex,
  required NostrEvent? noteEvent,
  required List<String> relays,
  required Future<String?> Function() readActiveSenderPubkey,
  required Future<NostrEvent> Function({
    required String content,
    required List<List<String>> tags,
  }) signZapRequest,
  TorProxyService? routing,
  ZapProviderLookup? discoveryLookupOverride,
  ZapInvoiceCallbackLookup? callbackLookupOverride,
  int Function()? routingGenerationOverride,
  bool Function()? isRouteReadyOverride,
  DateTime Function()? clock,
  ZapInvoiceNetwork expectedNetwork = ZapInvoiceNetwork.bitcoin,
  ZapExternalRequestControl? control,
  void Function(ExternalZapProgressStage stage)? onStageChanged,
}) async {
  final quote = await acquireExternalWalletZapQuote(
    sats: sats,
    comment: comment,
    recipientLud16: recipientLud16,
    recipientPubkeyHex: recipientPubkeyHex,
    noteEvent: noteEvent,
    relays: relays,
    readActiveSenderPubkey: readActiveSenderPubkey,
    signZapRequest: signZapRequest,
    routing: routing,
    discoveryLookupOverride: discoveryLookupOverride,
    callbackLookupOverride: callbackLookupOverride,
    routingGenerationOverride: routingGenerationOverride,
    isRouteReadyOverride: isRouteReadyOverride,
    clock: clock,
    expectedNetwork: expectedNetwork,
    control: control,
    onStageChanged: onStageChanged,
  );
  return quote.invoice;
}
