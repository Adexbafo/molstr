import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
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
const int _kMaxPaymentRelays = 8;

final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');
final RegExp _controlOrWhitespace = RegExp(r'[\x00-\x20\x7f]');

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
    final configuredRelays = parsed.queryParametersAll['relay'] ?? const [];
    if (configuredRelays.length > _kMaxPaymentRelays) {
      throw const FormatException('Use at most eight wallet relays.');
    }
    final relays = <String>[];
    for (final relay in configuredRelays) {
      final relayUri = Uri.tryParse(relay.trim());
      if (relayUri == null ||
          relayUri.scheme.toLowerCase() != 'wss' ||
          relayUri.host.isEmpty ||
          relayUri.userInfo.isNotEmpty) {
        throw const FormatException('Invalid relay in connection string.');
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
      relays: List<String>.unmodifiable(relays),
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
  } catch (_) {
    debugLog('MolStr: could not parse NWC response.');
    return null;
  }
}

/// Read-only probe statuses contain no relay URLs, keys, or exception text.
/// The optional info is untrusted signed service metadata, not a response to
/// an encrypted wallet request.
enum NwcInfoProbeStatus {
  found,
  cancelled,
  connectionFailed,
  subscriptionClosed,
  timedOut,
  noInfoEvent,
  invalidInfoEvent,
}

class NwcInfoProbeResult {
  const NwcInfoProbeResult(this.status, {this.info});
  final NwcInfoProbeStatus status;
  final String? info;
}

/// Query the signed service-info event. This is not an encrypted get_info
/// response and must not be presented as proof that the wallet works. One
/// overall deadline covers handshake and response on at most eight relays.
/// Cancellation retires local reads only; it never revokes a wallet credential.
Future<NwcInfoProbeResult> probeWalletInfo({
  required NwcConnection connection,
  Duration timeout = const Duration(seconds: 10),
  NwcPublicationControl? publicationControl,
}) async {
  final control = publicationControl ?? NwcPublicationControl();
  if (!control._claim() || control.isCancelled) {
    return const NwcInfoProbeResult(NwcInfoProbeStatus.cancelled);
  }
  if (timeout <= Duration.zero ||
      timeout > const Duration(seconds: 30) ||
      connection.relays.isEmpty ||
      connection.relays.length > _kMaxPaymentRelays) {
    return const NwcInfoProbeResult(NwcInfoProbeStatus.invalidInfoEvent);
  }
  final relays = List<String>.unmodifiable(connection.relays.toSet());
  final walletPubkey = connection.walletPubkey.toLowerCase();
  final route = TorProxyService.activeInstalledService;
  final generation = route?.routingGeneration;
  bool routeCurrent() =>
      identical(route, TorProxyService.activeInstalledService) &&
      generation == route?.routingGeneration;
  void routeChanged() {
    if (!routeCurrent()) control.cancel();
  }

  route?.addRoutingListener(routeChanged);
  var timedOut = false;
  final deadline = Timer(timeout, () {
    if (!control.isCancelled) {
      timedOut = true;
      control.cancel();
    }
  });
  NwcInfoProbeResult stopped() => NwcInfoProbeResult(
      timedOut ? NwcInfoProbeStatus.timedOut : NwcInfoProbeStatus.cancelled);
  Future<NwcInfoProbeResult> query(String relay) async {
    RoutedWebSocket? socket;
    WebSocketChannel? channel;
    StreamSubscription<dynamic>? subscription;
    var connected = false;
    var invalid = false;
    final done = Completer<NwcInfoProbeResult>();
    final subId = 'molstr-info-${DateTime.now().microsecondsSinceEpoch}';
    void finish(NwcInfoProbeResult result) {
      if (!done.isCompleted) done.complete(result);
    }

    try {
      if (control.isCancelled || !routeCurrent()) return stopped();
      socket = TorProxyService.connectInstalledCancellableWebSocket(
          Uri.parse(relay));
      channel = socket.channel;
      final ready = await Future.any<bool>([
        channel.ready.then((_) => true, onError: (Object _) => false),
        control._cancelled.future.then((_) => false),
      ]);
      if (control.isCancelled || !routeCurrent()) return stopped();
      if (!ready) {
        return const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed);
      }
      connected = true;
      subscription = channel.stream.listen((raw) {
        if (raw is! String || !IngressLimits.acceptMessage(raw)) return;
        final frame = safeJsonDecode(raw);
        if (frame is! List || frame.length < 2 || frame[1] != subId) return;
        if (frame[0] == 'EVENT' &&
            frame.length >= 3 &&
            frame[2] is Map<String, dynamic>) {
          final rawEvent = frame[2] as Map<String, dynamic>;
          if (!IngressLimits.acceptEvent(rawEvent)) {
            invalid = true;
            return;
          }
          final event = NostrEvent.fromJsonVerified(rawEvent);
          if (event == null ||
              event.kind != kNwcInfoKind ||
              event.pubkey != walletPubkey) {
            invalid = true;
            return;
          }
          finish(NwcInfoProbeResult(NwcInfoProbeStatus.found,
              info: event.content));
        } else if (frame[0] == 'EOSE') {
          finish(NwcInfoProbeResult(invalid
              ? NwcInfoProbeStatus.invalidInfoEvent
              : NwcInfoProbeStatus.noInfoEvent));
        } else if (frame[0] == 'CLOSED') {
          finish(
              const NwcInfoProbeResult(NwcInfoProbeStatus.subscriptionClosed));
        }
      },
          onError: (Object _) => finish(
              const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed)),
          onDone: () => finish(
              const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed)));
      channel.sink.add(jsonEncode([
        'REQ',
        subId,
        {
          'kinds': [kNwcInfoKind],
          'authors': [walletPubkey],
          'limit': 1,
        }
      ]));
      final result = await Future.any<NwcInfoProbeResult>([
        done.future,
        control._cancelled.future.then((_) => stopped()),
      ]);
      return control.isCancelled || !routeCurrent() ? stopped() : result;
    } catch (_) {
      return NwcInfoProbeResult(connected
          ? NwcInfoProbeStatus.timedOut
          : NwcInfoProbeStatus.connectionFailed);
    } finally {
      if (channel != null) {
        try {
          channel.sink.add(jsonEncode(['CLOSE', subId]));
        } catch (_) {}
        unawaited(channel.sink.close().catchError((_) {}));
      }
      socket?.abort();
      await subscription?.cancel();
    }
  }

  try {
    final results = await Future.wait(relays.map(query));
    // A slow peer must not erase info already observed on another relay.
    // Explicit cancellation/context retirement still discards every result.
    if ((!timedOut && control.isCancelled) || !routeCurrent()) return stopped();
    for (final status in [
      NwcInfoProbeStatus.found,
      NwcInfoProbeStatus.invalidInfoEvent,
      NwcInfoProbeStatus.noInfoEvent,
      NwcInfoProbeStatus.subscriptionClosed,
      NwcInfoProbeStatus.timedOut,
      NwcInfoProbeStatus.connectionFailed
    ]) {
      for (final result in results) {
        if (result.status == status) return result;
      }
    }
    return const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed);
  } finally {
    deadline.cancel();
    route?.removeRoutingListener(routeChanged);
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
  final events = query.events
      .where((event) =>
          event.kind == kNwcInfoKind && event.pubkey == connection.walletPubkey)
      .toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  if (!query.reachedRelay || events.isEmpty) return null;
  return events.first.content;
}

enum NwcRequestProblem { connection, subscriptionClosed, subscriptionTimeout }

class NwcRequestUnavailable implements Exception {
  const NwcRequestUnavailable(this.problem);
  final NwcRequestProblem problem;
  @override
  String toString() => switch (problem) {
        NwcRequestProblem.connection =>
          'Could not establish or keep a wallet relay connection.',
        NwcRequestProblem.subscriptionClosed =>
          'The wallet relay closed the response subscription.',
        NwcRequestProblem.subscriptionTimeout =>
          'The wallet relay did not acknowledge the response subscription.',
      };
}

/// The optional pre-publication hook refused or failed. The error deliberately
/// contains no callback exception text, invoice, relay URL, or wallet data.
class NwcRequestPreparationFailed implements Exception {
  const NwcRequestPreparationFailed();
  @override
  String toString() => 'Wallet request preparation failed before publication.';
}

/// A synchronous experimental payment publication check refused or threw.
/// The message does not include exception text, wallet data, or request data.
/// This only says this invocation did not attempt publication; a preparation
/// callback may already have committed, and other paths/devices may have sent.
class NwcPublicationGateRejected implements Exception {
  const NwcPublicationGateRejected();
  @override
  String toString() => 'Wallet publication check rejected the request.';
}

/// A matching-subscription EVENT was processed before this payment attempted
/// publication. It may be unauthenticated or malformed; it is not proof of a
/// response, payment, or failure. Stop this invocation without relay fallback.
/// A prior reservation must remain unknown and must not authorize a retry.
class NwcUnexpectedEarlyResponse implements Exception {
  const NwcUnexpectedEarlyResponse();
  @override
  String toString() => 'Unexpected event before wallet request publication.';
}

/// Cooperative, single-use cancellation for one NWC request in this isolate.
///
/// Cancel before publication to stop this transport from publishing. Cancel
/// after an attempt only stops waiting; it cannot retract the event or prove
/// payment failure. Callers must explicitly cancel: a timeout on the returned
/// Future alone does not do so. This is NOT payment authorization, durable
/// retry protection, or a cross-isolate/process/device lock.
class NwcPublicationControl {
  bool _claimed = false;
  bool _publicationAttempted = false;
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  bool get publicationAttempted => _publicationAttempted;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  bool _claim() {
    if (_claimed) return false;
    _claimed = true;
    return true;
  }

  // Runs synchronously, without an await between this check and sink.add.
  bool _beginPublication() {
    if (isCancelled) return false;
    _publicationAttempted = true;
    return true;
  }
}

/// This invocation was cancelled before this transport attempted publication.
/// It does not prove a prior attempt, another client, or wallet did nothing.
class NwcRequestCancelledBeforePublication implements Exception {
  const NwcRequestCancelledBeforePublication();
  @override
  String toString() => 'Wallet request cancelled before publication.';
}

class _RawLoopbackHttpOverrides extends HttpOverrides {}

/// Wallet relay routing was unapproved at start or changed before publication.
/// Deliberately omits relay URLs, proxy settings, and wallet material.
class NwcRoutingRejected implements Exception {
  const NwcRoutingRejected();
  @override
  String toString() => 'Wallet relay routing policy rejected the request.';
}

/// Explicit routing contract required for every `pay_invoice` NWC request.
///
/// Production instances bind sockets to an installed [TorProxyService], enforce
/// `wss://` domain relays (blocking cleartext `ws://`, IP literals, and `.onion`
/// when Tor is disabled), and abort upgrading/open WebSockets if routing changes.
class NwcRelayRoute {
  NwcRelayRoute(
    TorProxyService routing, {
    @visibleForTesting SecurityContext? securityContextForTesting,
  })  : _isCurrentlyValid = (() =>
            routing.isInstalled &&
            (!routing.config.enabled || routing.isSupported)),
        _generation = (() => routing.routingGeneration),
        _addListener = routing.addRoutingListener,
        _removeListener = routing.removeRoutingListener,
        _isApprovedRelayUrl = ((raw) => _isValidProductionRelayUrl(
              raw,
              torEnabled: routing.config.enabled,
            )),
        _connect = ((uri) {
          final routed = routing.connectCancellableWebSocket(
            uri,
            securityContext: securityContextForTesting,
          );
          return _NwcSocketConnection(routed.channel, routed.abort);
        });

  /// Test-only loopback route restricted strictly to `ws://127.0.0.1:<port>`.
  @visibleForTesting
  NwcRelayRoute.loopbackForTesting({TorProxyService? routing})
      : _isCurrentlyValid = (() =>
            routing == null ||
            (routing.isInstalled &&
                (!routing.config.enabled || routing.isSupported))),
        _generation = (() => routing?.routingGeneration ?? 0),
        _addListener = (routing?.addRoutingListener ?? _noopListener),
        _removeListener = (routing?.removeRoutingListener ?? _noopListener),
        _isApprovedRelayUrl = _isValidLoopbackTestRelayUrl,
        _connect = ((uri) {
          if (routing != null) {
            final routed = routing.connectCancellableWebSocket(uri);
            return _NwcSocketConnection(routed.channel, routed.abort);
          }
          final client = _RawLoopbackHttpOverrides().createHttpClient(null);
          final channel = IOWebSocketChannel.connect(uri, customClient: client);
          unawaited(
            channel.ready.then<void>(
              (_) => client.close(),
              onError: (Object _) => client.close(force: true),
            ),
          );
          return _NwcSocketConnection(channel, () {
            try {
              client.close(force: true);
            } catch (_) {}
            try {
              unawaited(channel.sink.close().catchError((_) {}));
            } catch (_) {}
          });
        });

  final bool Function() _isCurrentlyValid;
  final int Function() _generation;
  final void Function(VoidCallback) _addListener;
  final void Function(VoidCallback) _removeListener;
  final bool Function(String) _isApprovedRelayUrl;
  final _NwcSocketConnection Function(Uri) _connect;

  bool _isValidAtGeneration(int initialGeneration) =>
      _isCurrentlyValid() && _generation() == initialGeneration;

  static void _noopListener(VoidCallback _) {}

  static bool _isValidProductionRelayUrl(
    String rawRelay, {
    required bool torEnabled,
  }) {
    if (rawRelay != rawRelay.trim() ||
        rawRelay.isEmpty ||
        rawRelay.length > 256 ||
        _controlOrWhitespace.hasMatch(rawRelay)) {
      return false;
    }
    final uri = Uri.tryParse(rawRelay);
    if (uri == null ||
        uri.scheme != 'wss' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return false;
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.internal')) {
      return false;
    }
    if (host.endsWith('.onion') && !torEnabled) {
      return false;
    }
    if (InternetAddress.tryParse(host) != null) {
      return false;
    }
    return true;
  }

  static bool _isValidLoopbackTestRelayUrl(String rawRelay) {
    if (rawRelay != rawRelay.trim() ||
        rawRelay.isEmpty ||
        rawRelay.length > 256 ||
        _controlOrWhitespace.hasMatch(rawRelay)) {
      return false;
    }
    final uri = Uri.tryParse(rawRelay);
    if (uri == null || uri.userInfo.isNotEmpty || uri.hasFragment) {
      return false;
    }
    return uri.scheme == 'ws' &&
        uri.host == '127.0.0.1' &&
        uri.hasPort &&
        uri.port >= 1 &&
        uri.port <= 65535;
  }
}

class _NwcSocketConnection {
  _NwcSocketConnection(this.channel, this._abort);

  factory _NwcSocketConnection.installed(Uri uri) {
    final routed = TorProxyService.connectInstalledCancellableWebSocket(uri);
    return _NwcSocketConnection(routed.channel, routed.abort);
  }

  final WebSocketChannel channel;
  final void Function() _abort;
  bool upgraded = false;
  bool subscribed = false;

  void abort() => _abort();
}

Future<NwcResponse?> sendNwcRequest({
  required NwcConnection connection,
  required RelayService relayService,
  required String method,
  Map<String, dynamic> params = const {},
  NwcEncryption encryption = NwcEncryption.nip44V2,
  Duration overallTimeout = const Duration(seconds: 30),
  // Required for `pay_invoice`, disallowed on read-only methods.
  // Called after signing but before opening any socket. A true result is NOT
  // payment authorization or proof of durable persistence. Callers must bound
  // this future, handle uncertain commits, and avoid logging the ID; it can
  // correlate private wallet activity. Timeout on the outer Future does NOT
  // cancel it: use publicationControl.cancel() explicitly. Cancellation cannot
  // undo a journal commit or a publication attempt. Connected-wallet zaps remain
  // disabled in the app UI.
  Future<bool> Function(String requestId)? beforePublish,
  // Required for `pay_invoice`, optional on read-only methods.
  NwcPublicationControl? publicationControl,
  // Required for `pay_invoice`, disallowed on read-only methods.
  // Runs synchronously after EOSE and directly before publication. False or an
  // exception prevents this invocation from publishing or trying another relay.
  bool Function()? beforePublicationAttempt,
  // Required for `pay_invoice`, optional on read-only methods.
  NwcRelayRoute? relayRoute,
}) async {
  final isPayment = method == 'pay_invoice';
  final isReadOnly = method == 'get_info' || method == 'get_balance';
  if (!isPayment && !isReadOnly) {
    throw ArgumentError.value(method, 'method', 'Unsupported NWC method.');
  }
  if (isReadOnly &&
      (beforePublish != null || beforePublicationAttempt != null)) {
    throw ArgumentError(
      'Payment preparation and publication checks are only for pay_invoice.',
    );
  }
  if (isPayment) {
    if (publicationControl == null) {
      throw ArgumentError.notNull('publicationControl');
    }
    if (beforePublish == null) {
      throw ArgumentError.notNull('beforePublish');
    }
    if (beforePublicationAttempt == null) {
      throw ArgumentError.notNull('beforePublicationAttempt');
    }
    if (relayRoute == null) {
      throw ArgumentError.notNull('relayRoute');
    }
    final invoiceParam = params['invoice'];
    if (params.length != 1 ||
        invoiceParam is! String ||
        invoiceParam.isEmpty ||
        invoiceParam != invoiceParam.trim()) {
      throw ArgumentError('pay_invoice requires a single trimmed invoice.');
    }
    final uniqueRelays = connection.relays.toSet();
    if (!_hex64.hasMatch(connection.walletPubkey) ||
        !_hex64.hasMatch(connection.secret) ||
        uniqueRelays.isEmpty ||
        uniqueRelays.length > _kMaxPaymentRelays) {
      throw ArgumentError('Invalid NWC connection for pay_invoice.');
    }
  }
  final control = publicationControl ?? NwcPublicationControl();
  if (!control._claim()) {
    throw StateError('NWC publication control already used.');
  }
  if (control.isCancelled) {
    throw const NwcRequestCancelledBeforePublication();
  }
  final uniqueRelays = connection.relays.toSet();
  if (uniqueRelays.isEmpty || uniqueRelays.length > _kMaxPaymentRelays) {
    throw ArgumentError('Use between one and eight wallet relays.');
  }
  if (relayRoute != null) {
    if (!relayRoute._isCurrentlyValid() ||
        !uniqueRelays.every(relayRoute._isApprovedRelayUrl)) {
      throw const NwcRoutingRejected();
    }
  }

  final initialRouteGeneration = relayRoute?._generation() ?? 0;
  bool isRouteStillValid() =>
      relayRoute == null ||
      relayRoute._isValidAtGeneration(initialRouteGeneration);

  final activeConnections = <_NwcSocketConnection>[];
  final subscriptions = <StreamSubscription<dynamic>>[];
  final routeInvalidated = Completer<void>();
  VoidCallback? routeListener;
  if (relayRoute != null) {
    routeListener = () {
      if (!isRouteStillValid()) {
        if (!routeInvalidated.isCompleted) {
          routeInvalidated.complete();
        }
        for (final conn in activeConnections) {
          conn.abort();
        }
      }
    };
    relayRoute._addListener(routeListener);
  }

  final subId = 'molstr-nwc-${DateTime.now().microsecondsSinceEpoch}';
  try {
    final request = await buildNwcRequest(
      connection: connection,
      method: method,
      params: params,
      encryption: encryption,
    );
    if (control.isCancelled) {
      throw const NwcRequestCancelledBeforePublication();
    }
    if (routeInvalidated.isCompleted || !isRouteStillValid()) {
      throw const NwcRoutingRejected();
    }
    if (beforePublish != null) {
      try {
        final prepared = await Future.any<bool>([
          Future<bool>.sync(() => beforePublish(request.id)),
          control._cancelled.future.then((_) => false),
          routeInvalidated.future.then((_) => false),
        ]);
        if (control.isCancelled) {
          throw const NwcRequestCancelledBeforePublication();
        }
        if (routeInvalidated.isCompleted || !isRouteStillValid()) {
          throw const NwcRoutingRejected();
        }
        if (!prepared) throw const NwcRequestPreparationFailed();
      } on NwcRequestCancelledBeforePublication {
        rethrow;
      } on NwcRoutingRejected {
        rethrow;
      } catch (_) {
        // The callback may have committed despite failure or cancellation. Do not
        // leak its exception text or open a wallet relay socket here.
        throw const NwcRequestPreparationFailed();
      }
    }
    if (control.isCancelled) {
      throw const NwcRequestCancelledBeforePublication();
    }
    if (routeInvalidated.isCompleted || !isRouteStillValid()) {
      throw const NwcRoutingRejected();
    }
    // NIP-47 replies are ephemeral. Subscribe *before* sending the request
    // on each socket; polling after publish loses fast replies on relays that
    // correctly do not store ephemeral events. Never retry a payment request.
    final response = Completer<NwcResponse>();
    var publishAttempted = false;
    var earlyPaymentEvent = false;
    final earlyPaymentDetected = Completer<void>();
    var gateRejected = false;
    var subscriptionClosed = false;
    var subscriptionTimedOut = false;
    final filter = <String, dynamic>{
      'kinds': [kNwcResponseKind],
      'authors': [connection.walletPubkey],
      '#p': [connection.clientPubkey],
      '#e': [request.id],
    };

    Future<void> connectAndSend(String relay) async {
      if (control.isCancelled ||
          routeInvalidated.isCompleted ||
          !isRouteStillValid() ||
          (isPayment && earlyPaymentEvent)) {
        return;
      }
      _NwcSocketConnection? conn;
      try {
        final uri = Uri.parse(relay);
        conn = relayRoute != null
            ? relayRoute._connect(uri)
            : _NwcSocketConnection.installed(uri);
        activeConnections.add(conn);
        final readyFuture = conn.channel.ready.then<bool>(
          (_) => true,
          onError: (Object _) => false,
        );
        if (control.isCancelled ||
            routeInvalidated.isCompleted ||
            !isRouteStillValid()) {
          conn.abort();
          return;
        }
        final connected = await Future.any<bool>([
          readyFuture,
          control._cancelled.future.then((_) => false),
          routeInvalidated.future.then((_) => false),
          earlyPaymentDetected.future.then((_) => false),
        ]).timeout(const Duration(seconds: 8));
        if (!connected ||
            control.isCancelled ||
            routeInvalidated.isCompleted ||
            !isRouteStillValid() ||
            earlyPaymentEvent) {
          conn.abort();
          return;
        }
        conn.upgraded = true;
        final subscribed = Completer<bool>();
        void finishSubscription(bool ready) {
          if (!subscribed.isCompleted) subscribed.complete(ready);
        }

        final subscription = conn.channel.stream.listen((raw) async {
          if (raw is! String || !IngressLimits.acceptMessage(raw)) return;
          try {
            final message = safeJsonDecode(raw);
            if (message is! List || message.length < 2 || message[1] != subId) {
              return;
            }
            // Latch BEFORE any potentially asynchronous verification. A relay
            // may send a malformed or forged EVENT to deny service; stopping is
            // deliberately conservative. It cannot establish wallet identity or
            // payment, and unread/elsewhere events remain outside this fence.
            if (isPayment && !publishAttempted && message[0] == 'EVENT') {
              earlyPaymentEvent = true;
              if (!earlyPaymentDetected.isCompleted) {
                earlyPaymentDetected.complete();
              }
              finishSubscription(false);
              return;
            }
            if (message[0] == 'EOSE') {
              finishSubscription(true);
              return;
            }
            if (message[0] == 'CLOSED') {
              subscriptionClosed = true;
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
        conn.subscribed = true;
        conn.channel.sink.add(jsonEncode(['REQ', subId, filter]));
        // Wait for EOSE so the relay has acknowledged the subscription before
        // any ephemeral wallet response can arrive.
        final ready = await Future.any<bool>([
          subscribed.future,
          control._cancelled.future.then((_) => false),
          routeInvalidated.future.then((_) => false),
          earlyPaymentDetected.future.then((_) => false),
        ]).timeout(const Duration(seconds: 8), onTimeout: () {
          subscriptionTimedOut = true;
          return false;
        });
        if (control.isCancelled ||
            routeInvalidated.isCompleted ||
            !isRouteStillValid() ||
            earlyPaymentEvent) {
          conn.abort();
          return;
        }
        if (!ready) {
          return;
        }
        if (beforePublicationAttempt != null) {
          var allowed = false;
          try {
            allowed = beforePublicationAttempt();
          } catch (_) {
            // Do not expose the callback's exception or request information.
          }
          if (!allowed) {
            gateRejected = true;
            return;
          }
        }
        if (routeInvalidated.isCompleted || !isRouteStillValid()) {
          conn.abort();
          return;
        }
        if (!control._beginPublication()) return;
        // No await between the final synchronous check, route check,
        // cancellation check and publication attempt. Mark before sending:
        // the wallet may act even if sink.add later fails.
        publishAttempted = true;
        conn.channel.sink.add(jsonEncode(['EVENT', request.toJson()]));
      } catch (_) {
        conn?.abort();
        // Try other configured relays if pre-publication and still valid.
      }
    }

    if (isPayment) {
      // Only move to another relay while no publication has been attempted.
      // Once sink.add is attempted its outcome is ambiguous even if it throws:
      // another relay could cause the wallet to process the same payment twice.
      // Separate callers or a relay replay can still duplicate delivery; this
      // alone is NOT a payment authorization or durable retry protection.
      for (final relay in uniqueRelays) {
        await connectAndSend(relay);
        if (publishAttempted ||
            control.isCancelled ||
            routeInvalidated.isCompleted ||
            !isRouteStillValid() ||
            gateRejected ||
            earlyPaymentEvent) {
          break;
        }
      }
    } else {
      await Future.wait(uniqueRelays.map(connectAndSend));
    }
    if (!publishAttempted && earlyPaymentEvent) {
      throw const NwcUnexpectedEarlyResponse();
    }
    if (!publishAttempted && control.isCancelled) {
      throw const NwcRequestCancelledBeforePublication();
    }
    if (!publishAttempted &&
        (routeInvalidated.isCompleted || !isRouteStillValid())) {
      throw const NwcRoutingRejected();
    }
    if (!publishAttempted && gateRejected) {
      throw const NwcPublicationGateRejected();
    }
    if (!publishAttempted) {
      throw NwcRequestUnavailable(subscriptionClosed
          ? NwcRequestProblem.subscriptionClosed
          : subscriptionTimedOut
              ? NwcRequestProblem.subscriptionTimeout
              : NwcRequestProblem.connection);
    }
    // After publication, cancellation, route change, or timeout only stops
    // waiting. The wallet may still pay; neither null nor cancellation permits
    // a retry.
    return await Future.any<NwcResponse?>([
      response.future.then<NwcResponse?>((value) => value),
      control._cancelled.future.then<NwcResponse?>((_) => null),
      routeInvalidated.future.then<NwcResponse?>((_) => null),
    ]).timeout(overallTimeout, onTimeout: () => null);
  } finally {
    if (routeListener != null && relayRoute != null) {
      relayRoute._removeListener(routeListener);
    }
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    for (final conn in activeConnections) {
      try {
        if (conn.subscribed) {
          conn.channel.sink.add(jsonEncode(['CLOSE', subId]));
        }
        if (!conn.upgraded) {
          conn.abort();
        } else {
          unawaited(conn.channel.sink.close().catchError((_) {}));
        }
      } catch (_) {
        conn.abort();
      }
    }
  }
}

Future<NwcResponse?> walletGetInfo({
  required NwcConnection connection,
  required RelayService relayService,
  NwcEncryption encryption = NwcEncryption.nip44V2,
  NwcRelayRoute? relayRoute,
  NwcPublicationControl? publicationControl,
}) {
  return sendNwcRequest(
    connection: connection,
    relayService: relayService,
    method: 'get_info',
    encryption: encryption,
    relayRoute: relayRoute,
    publicationControl: publicationControl,
  );
}

Future<NwcResponse?> walletGetBalance({
  required NwcConnection connection,
  required RelayService relayService,
  NwcEncryption encryption = NwcEncryption.nip44V2,
  NwcRelayRoute? relayRoute,
  NwcPublicationControl? publicationControl,
}) {
  return sendNwcRequest(
    connection: connection,
    relayService: relayService,
    method: 'get_balance',
    encryption: encryption,
    relayRoute: relayRoute,
    publicationControl: publicationControl,
  );
}
