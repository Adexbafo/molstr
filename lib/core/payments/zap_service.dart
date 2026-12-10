import 'dart:convert';

import 'package:http/http.dart' as http;

import '../nostr/nostr_event.dart';
import 'lnurl.dart';
import 'zap_invoice_preflight.dart';
import '../nostr/safe_json.dart';

List<List<String>> buildZapRequestTags({
  required String recipientPubkeyHex,
  required int amountMsats,
  required List<String> relays,
  String? eventId,
}) {
  final pubkey = recipientPubkeyHex.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(pubkey)) {
    throw const FormatException('Invalid recipient key.');
  }
  if (amountMsats <= 0) {
    throw const FormatException('Amount must be greater than zero.');
  }
  String? normalizedEventId;
  if (eventId != null) {
    final e = eventId.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(e)) {
      throw const FormatException('Invalid event id.');
    }
    normalizedEventId = e;
  }
  final cleanRelays =
      relays.map((r) => r.trim()).where((r) => r.isNotEmpty).take(5).toList();
  return [
    ['p', pubkey],
    if (cleanRelays.isNotEmpty) ['relays', ...cleanRelays],
    ['amount', amountMsats.toString()],
    if (normalizedEventId != null) ['e', normalizedEventId],
  ];
}

Future<String> fetchZapInvoice({
  required LnurlPayParams params,
  required NostrEvent zapRequest,
  required int amountMsats,
  http.Client? client,
}) async {
  validateAmountMsats(amountMsats, params);
  final amountTags = zapRequest.tags
      .where((tag) => tag.isNotEmpty && tag[0] == 'amount')
      .toList();
  if (zapRequest.kind != 9734 ||
      !zapRequest.verify() ||
      amountTags.length != 1 ||
      amountTags.single.length < 2 ||
      amountTags.single[1] != amountMsats.toString()) {
    throw const FormatException('Invalid zap request.');
  }
  final requestJson = jsonEncode(zapRequest.toJson());
  final callbackUri = Uri.parse(params.callback);
  final requestUri = callbackUri.replace(queryParameters: {
    ...callbackUri.queryParameters,
    'amount': amountMsats.toString(),
    'nostr': requestJson,
  });
  final res =
      await (client == null ? http.get(requestUri) : client.get(requestUri))
          .timeout(const Duration(seconds: 12));
  if (res.statusCode != 200) {
    throw Exception('Invoice request failed (${res.statusCode}).');
  }
  try {
    final data = safeJsonDecode(res.body);
    final pr = data is Map ? data['pr'] : null;
    if (pr is! String || pr.isEmpty) {
      throw const FormatException('LNURL server did not return an invoice.');
    }
    preflightZapInvoice(
      invoice: pr,
      expectedMsats: amountMsats,
      requestJson: requestJson,
    );
    return pr;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('Invalid invoice response.');
  }
}
