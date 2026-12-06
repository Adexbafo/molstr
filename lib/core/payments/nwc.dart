import 'dart:async';
import 'dart:convert';

import 'package:bip340/bip340.dart' as bip340;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/ingress_limits.dart';

import '../nostr/nostr_event.dart';
import '../nostr/relay_service.dart';
import 'nwc_cipher.dart';
import '../log.dart';
import '../nostr/safe_json.dart';

const int kNwcRequestKind = 23194;
const int kNwcResponseKind = 23195;
const int kNwcInfoKind = 13194;

class NwcConnection {
  const NwcConnection({
    required this.walletPubkey,
    required this.relays,
    required this.secret,
  });

  final String walletPubkey;
  final List<String> relays;
  final String secret;

  String get clientPubkey => bip340.getPublicKey(secret);

  static NwcConnection parse(String uri) {
    final parsed = Uri.tryParse(uri.trim());
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'nostr+walletconnect') {
      throw const FormatException(
        'Connection strings start with nostr+walletconnect://',
      );
    }
    final wallet = parsed.host.toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(wallet)) {
      throw const FormatException('Invalid wallet service public key.');
    }
    final secrets = parsed.queryParametersAll['secret'] ?? const [];
    if (secrets.length != 1 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(secrets.first)) {
      throw const FormatException(
        'Connection string must contain one 64-character hex secret.',
      );
    }
    final relays = <String>[];
    for (final relay in parsed.queryParametersAll['relay'] ?? const []) {
      final relayUri = Uri.tryParse(relay.trim());
      if (relayUri == null ||
          relayUri.scheme.toLowerCase() != 'wss' ||
          relayUri.host.isEmpty ||
          relayUri.userInfo.isNotEmpty) {
        throw FormatException('Invalid relay in connection string: $relay');
      }
      relays.add(relay.trim());
    }
    if (relays.isEmpty) {
      throw const FormatException(
        'Connection string must contain at least one relay.',
      );
    }
    return NwcConnection(
      walletPubkey: wallet,
      relays: relays,
      secret: secrets.first,
    );
  }
}

class NwcResponse {
  const NwcResponse({
    required this.requestId,
    required this.success,
    required this.resultType,
    this.result = const {},
    this.errorCode,
    this.errorMessage,
  });

  final String requestId;
  final bool success;
  final String resultType;
  final Map<String, dynamic> result;
  final String? errorCode;
  final String? errorMessage;
}

Future<NostrEvent> buildNwcRequest({
  required NwcConnection connection,
  required String method,
  required Map<String, dynamic> params,
  NwcEncryption encryption = NwcEncryption.nip44V2,
  int? createdAt,
}) async {
  final payload = jsonEncode({'method': method, 'params': params});
  final content = await encryptNwcContent(
    plaintext: payload,
    secret: connection.secret,
    peerPubkey: connection.walletPubkey,
    mode: encryption,
  );
  return NostrEvent.sign(
    privateKeyHex: connection.secret,
    kind: kNwcRequestKind,
    content: content,
    tags: [
      ['p', connection.walletPubkey],
      if (encryption == NwcEncryption.nip44V2) ['encryption', 'nip44_v2'],
    ],
    createdAt: createdAt,
  );
}

Future<NwcResponse?> parseNwcResponse({
  required NostrEvent response,
  required NostrEvent request,
  required NwcConnection connection,
}) async {
  try {
    if (response.kind != kNwcResponseKind) return null;
    final fromWallet =
        response.pubkey.toLowerCase() == connection.walletPubkey.toLowerCase();
    if (!fromWallet) return null;
    final addressedToMe = response.tags.any(
      (tag) =>
          tag.length >= 2 &&
          tag[0] == 'p' &&
          tag[1].toLowerCase() == connection.clientPubkey,
    );
    if (!addressedToMe) return null;
    final matches = response.tags.where((tag) =>
        tag.length >= 2 &&
        tag[0] == 'e' &&
        tag[1].toLowerCase() == request.id.toLowerCase());
    if (matches.isEmpty) return null;

    final plaintext = await decryptNwcContent(
      payload: response.content,
      secret: connection.secret,
      peerPubkey: response.pubkey,
    );
    if (plaintext == null) return null;

    final decoded = safeJsonDecode(plaintext);
    if (decoded is! Map<String, dynamic>) return null;
    final resultType = decoded['result_type'];
    if (resultType is! String) return null;
    final error = decoded['error'];
    final result = decoded['result'];
    String? errorCode;
    String? errorMessage;
    if (error is Map<String, dynamic>) {
      errorCode = error['code'] is String ? error['code'] : null;
      errorMessage = error['message'] is String ? error['message'] : null;
    }
    return NwcResponse(
      requestId: request.id,
      success: error == null && result is Map<String, dynamic>,
      resultType: resultType,
      result: result is Map<String, dynamic> ? result : const {},
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  } catch (e) {
    debugLog('MolStr: could not parse NWC response: $e');
    return null;
  }
}

Future<String?> fetchWalletInfo({
  required NwcConnection connection,
  required RelayService relayService,
}) async {
  final query = await relayService.queryEvents(
    {
      'kinds': [kNwcInfoKind],
      'authors': [connection.walletPubkey],
      'limit': 1,
    },
    connection.relays,
  );
  if (!query.reachedRelay || query.events.isEmpty) return null;
  query.events.sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return query.events.first.content;
}

Future<NwcResponse?> sendNwcRequest({
  required NwcConnection connection,
  required RelayService relayService,
  required String method,
  Map<String, dynamic> params = const {},
  NwcEncryption encryption = NwcEncryption.nip44V2,
  Duration overallTimeout = const Duration(seconds: 30),
}) async {
  final request = await buildNwcRequest(
    connection: connection,
    method: method,
    params: params,
    encryption: encryption,
  );
  // NIP-47 replies are ephemeral. Subscribe *before* sending the request
  // on each socket; polling after publish loses fast replies on relays that
  // correctly do not store ephemeral events. Never retry a payment request.
  final response = Completer<NwcResponse>();
  final channels = <WebSocketChannel>[];
  final subscriptions = <StreamSubscription<dynamic>>[];
  var publishAttempted = false;
  final subId = 'molstr-nwc-${DateTime.now().microsecondsSinceEpoch}';
  final filter = <String, dynamic>{
    'kinds': [kNwcResponseKind],
    'authors': [connection.walletPubkey],
    '#p': [connection.clientPubkey],
    '#e': [request.id],
    'since': request.createdAt - 5,
  };

  Future<void> connectAndSend(String relay) async {
    try {
      final channel =
          TorProxyService.connectInstalledWebSocket(Uri.parse(relay));
      channels.add(channel);
      await channel.ready.timeout(const Duration(seconds: 8));
      final subscribed = Completer<bool>();
      void finishSubscription(bool ready) {
        if (!subscribed.isCompleted) subscribed.complete(ready);
      }

      final subscription = channel.stream.listen((raw) async {
        if (raw is! String || !IngressLimits.acceptMessage(raw)) return;
        try {
          final message = safeJsonDecode(raw);
          if (message is! List || message.length < 2 || message[1] != subId) {
            return;
          }
          if (message[0] == 'EOSE') {
            finishSubscription(true);
            return;
          }
          if (message[0] == 'CLOSED') {
            finishSubscription(false);
            return;
          }
          if (response.isCompleted ||
              message.length < 3 ||
              message[0] != 'EVENT' ||
              message[2] is! Map<String, dynamic>) {
            return;
          }
          final json = message[2] as Map<String, dynamic>;
          if (!IngressLimits.acceptEvent(json)) return;
          final event = NostrEvent.fromJsonVerified(json);
          if (event == null) return;
          final parsed = await parseNwcResponse(
            response: event,
            request: request,
            connection: connection,
          );
          if (parsed != null &&
              parsed.resultType == method &&
              !response.isCompleted) {
            response.complete(parsed);
          }
        } catch (_) {
          // Ignore untrusted/malformed relay messages.
        }
      },
          onError: (Object _) => finishSubscription(false),
          onDone: () => finishSubscription(false));
      subscriptions.add(subscription);
      channel.sink.add(jsonEncode(['REQ', subId, filter]));
      // Wait for EOSE so the relay has acknowledged the subscription before
      // any ephemeral wallet response can arrive.
      final ready = await subscribed.future
          .timeout(const Duration(seconds: 8), onTimeout: () => false);
      if (!ready) return;
      // Mark before sending: if publication is uncertain, a payment must not
      // be described as failed or automatically retried.
      publishAttempted = true;
      channel.sink.add(jsonEncode(['EVENT', request.toJson()]));
    } catch (_) {
      // Try other configured relays. No wallet secrets or payloads are logged.
    }
  }

  try {
    await Future.wait(connection.relays.toSet().map(connectAndSend));
    if (!publishAttempted) {
      throw Exception(
          'Could not connect to a wallet relay; no request was sent.');
    }
    return await response.future
        .then<NwcResponse?>((value) => value)
        .timeout(overallTimeout, onTimeout: () => null);
  } finally {
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    for (final channel in channels) {
      try {
        channel.sink.add(jsonEncode(['CLOSE', subId]));
        unawaited(channel.sink.close().catchError((_) {}));
      } catch (_) {}
    }
  }
}

Future<NwcResponse?> walletGetInfo({
  required NwcConnection connection,
  required RelayService relayService,
  NwcEncryption encryption = NwcEncryption.nip44V2,
}) {
  return sendNwcRequest(
    connection: connection,
    relayService: relayService,
    method: 'get_info',
    encryption: encryption,
  );
}

Future<NwcResponse?> walletGetBalance({
  required NwcConnection connection,
  required RelayService relayService,
  NwcEncryption encryption = NwcEncryption.nip44V2,
}) {
  return sendNwcRequest(
    connection: connection,
    relayService: relayService,
    method: 'get_balance',
    encryption: encryption,
  );
}

Future<NwcResponse?> walletPayInvoice({
  required NwcConnection connection,
  required RelayService relayService,
  required String invoice,
  NwcEncryption encryption = NwcEncryption.nip44V2,
}) {
  return sendNwcRequest(
    connection: connection,
    relayService: relayService,
    method: 'pay_invoice',
    params: {'invoice': invoice},
    encryption: encryption,
    overallTimeout: const Duration(seconds: 45),
  );
}
