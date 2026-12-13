import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/safe_json.dart';
import 'zap_provider_resolver.dart';

typedef _ResolveHost = Future<List<InternetAddress>> Function(String host);
typedef _Connect = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  int port,
);
typedef ZapDohResolver = Future<List<InternetAddress>> Function(
  String host, {
  required InternetAddress? torProxy,
  required int? torPort,
});

class _DohServerConfig {
  const _DohServerConfig({
    required this.ip,
    required this.tlsHost,
    required this.path,
  });

  final String ip;
  final String tlsHost;
  final String path;
}

const List<_DohServerConfig> _dohServers = <_DohServerConfig>[
  _DohServerConfig(
    ip: '1.1.1.1',
    tlsHost: 'cloudflare-dns.com',
    path: '/dns-query',
  ),
  _DohServerConfig(
    ip: '8.8.8.8',
    tlsHost: 'dns.google',
    path: '/resolve',
  ),
];

/// Transport contract for a single-use outgoing LNURL-pay invoice callback.
/// Production implementations must enforce HTTPS:443, public IP pinning, TLS
/// hostname verification, no redirects, bounded response size, and active Tor
/// SOCKS routing without direct fallback, and must abort I/O when cancelled.
abstract interface class ZapInvoiceCallbackLookup {
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  });
}

/// HTTPS transport for provider discovery and outgoing invoice callbacks.
/// Used by the hardened external-wallet invoice flow; connected-wallet NWC
/// payments and receipt displays remain disabled.
///
/// Supports globally routable IPv4, global unicast IPv6, and RFC 6052 Well-Known
/// NAT64 (`64:ff9b::/96` with public embedded IPv4). With Tor, DNS is resolved
/// via Tor's SOCKS RESOLVE extension (or encrypted DoH tunneled strictly over
/// the Tor SOCKS proxy when Orbot `AutomapHostsOnResolve` returns synthetic
/// `10.192.0.0/10` addresses or `0xF0` is unsupported), then the validated
/// public IP is sent in a separate SOCKS CONNECT. On clearnet mobile networks
/// where an Android `VpnService` returns synthetic FakeIP/Automap addresses,
/// falls back to encrypted DoH with full public-IP validation. Unsupported
/// proxies and uninstalled production routing services fail closed.
class ZapProviderHttpsLookup
    implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  ZapProviderHttpsLookup({required TorProxyService routing})
      : _routing = routing,
        _requireInstalled = true,
        _enableDohFallback = true,
        _dohResolveOverride = null,
        _resolveHost = _systemResolve,
        _connect = _systemConnect,
        _securityContext = null,
        _environmentProxy = _systemProxy;

  /// Test hooks must never be used by application code. Production always uses
  /// the system trust store, actual destination IP, and system DNS/DoH or Tor.
  @visibleForTesting
  ZapProviderHttpsLookup.forTesting({
    required TorProxyService routing,
    required Future<List<InternetAddress>> Function(String host) resolveHost,
    required Future<ConnectionTask<Socket>> Function(
      InternetAddress address,
      int port,
    ) connect,
    required SecurityContext? securityContext,
    required String Function(Uri url) environmentProxy,
    bool enableDohFallback = false,
    ZapDohResolver? dohResolve,
  })  : _routing = routing,
        _requireInstalled = false,
        _enableDohFallback = enableDohFallback || dohResolve != null,
        _dohResolveOverride = dohResolve,
        _resolveHost = resolveHost,
        _connect = connect,
        _securityContext = securityContext,
        _environmentProxy = environmentProxy;

  final TorProxyService _routing;
  final bool _requireInstalled;
  final bool _enableDohFallback;
  final ZapDohResolver? _dohResolveOverride;
  final _ResolveHost _resolveHost;
  final _Connect _connect;
  final SecurityContext? _securityContext;
  final String Function(Uri) _environmentProxy;

  @override
  ZapProviderLookupOperation start(Uri url) => _HttpsOperation(this, url);

  /// Pinned HTTPS transport for a user-initiated LNURL invoice callback.
  /// This validates the destination shape, public IP address, TLS certificate,
  /// redirect prohibition, response bounds, and active Tor routing, but does
  /// not authenticate the profile, the LNURL response, the request, the invoice,
  /// or the human payee. It is not connected to NWC automatic payments. The
  /// caller must bound time/concurrency, cancel stalled work, and recheck
  /// routing/freshness before use. The full URI contains the signed request;
  /// never log it. The callback host may differ from the Lightning-address host
  /// and will receive the signed request and the user's IP (or Tor exit IP).
  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) {
    final url = buildZapInvoiceCallbackUri(
      callback: callback,
      amountMsats: amountMsats,
      requestJson: requestJson,
    );
    return _HttpsOperation(this, url, approvedInvoiceCallback: true);
  }

  /// Pinned HTTPS transport for a standard LUD-06 / LUD-16 callback when the
  /// recipient Lightning address does not support NIP-57 Nostr zaps.
  ZapProviderLookupOperation startStandardLnurlCallback({
    required Uri callback,
    required int amountMsats,
    String? comment,
  }) {
    final url = buildStandardLnurlCallbackUri(
      callback: callback,
      amountMsats: amountMsats,
      comment: comment,
    );
    return _HttpsOperation(this, url, approvedInvoiceCallback: true);
  }

  static Future<List<InternetAddress>> _systemResolve(String host) =>
      InternetAddress.lookup(host, type: InternetAddressType.any);
  static Future<ConnectionTask<Socket>> _systemConnect(
    InternetAddress address,
    int port,
  ) =>
      Socket.startConnect(address, port);
  static String _systemProxy(Uri url) => HttpOverrides.runWithHttpOverrides(
        () => HttpClient.findProxyFromEnvironment(url),
        _NativeHttpOverrides(),
      );
}

/// Builds a bounded callback request URL. This checks URL shape only: the
/// caller must independently validate the signed request and recipient profile.
/// DNS/IP safety, TLS, redirect and Tor policy are enforced only by the
/// transport, not this builder. Never use the returned URL for logging.
Uri buildZapInvoiceCallbackUri({
  required Uri callback,
  required int amountMsats,
  required String requestJson,
}) {
  try {
    if (!isSafeZapInvoiceCallbackUri(callback) ||
        amountMsats <= 0 ||
        amountMsats > 2100000000000000000 ||
        requestJson.isEmpty ||
        requestJson.length > 16384 ||
        utf8.encode(requestJson).length > 16384) {
      throw const FormatException('Invalid invoice callback request.');
    }
    final existing = callback.queryParametersAll;
    if (existing.keys.any(
      (key) => key.toLowerCase() == 'amount' || key.toLowerCase() == 'nostr',
    )) {
      throw const FormatException('Conflicting invoice callback parameters.');
    }
    final url = callback.replace(
      queryParameters: <String, dynamic>{
        ...existing,
        'amount': amountMsats.toString(),
        'nostr': requestJson,
      },
    );
    if (url.toString().length > 65536) {
      throw const FormatException('Invoice callback request is too large.');
    }
    return url;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('Invalid invoice callback request.');
  }
}

/// Builds a bounded standard LUD-06 / LUD-16 callback request URL (`amount` +
/// optional `comment` without `nostr`).
Uri buildStandardLnurlCallbackUri({
  required Uri callback,
  required int amountMsats,
  String? comment,
}) {
  try {
    final trimmedComment = comment?.trim() ?? '';
    if (!isSafeZapInvoiceCallbackUri(callback) ||
        amountMsats <= 0 ||
        amountMsats > 2100000000000000000 ||
        trimmedComment.length > 560) {
      throw const FormatException('Invalid invoice callback request.');
    }
    final existing = callback.queryParametersAll;
    if (existing.keys.any(
      (key) =>
          key.toLowerCase() == 'amount' ||
          key.toLowerCase() == 'nostr' ||
          key.toLowerCase() == 'comment',
    )) {
      throw const FormatException('Conflicting invoice callback parameters.');
    }
    final url = callback.replace(
      queryParameters: <String, dynamic>{
        ...existing,
        'amount': amountMsats.toString(),
        if (trimmedComment.isNotEmpty) 'comment': trimmedComment,
      },
    );
    if (url.toString().length > 65536) {
      throw const FormatException('Invoice callback request is too large.');
    }
    return url;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('Invalid invoice callback request.');
  }
}

/// Composes the production transport with the bounded profile-key cache.
/// No automatic lookups start until a caller explicitly invokes resolve().
ZapProviderResolver createZapProviderResolver(TorProxyService routing) =>
    ZapProviderResolver(
      lookup: ZapProviderHttpsLookup(routing: routing),
      routingGeneration: () => routing.routingGeneration,
    );

class _NativeHttpOverrides extends HttpOverrides {}

class _HttpsOperation implements ZapProviderLookupOperation {
  _HttpsOperation(this.owner, this.url, {this.approvedInvoiceCallback = false})
      : generation = owner._routing.routingGeneration,
        config = owner._routing.config {
    owner._routing.addRoutingListener(cancel);
    result = _run().whenComplete(() {
      owner._routing.removeRoutingListener(cancel);
      _client?.close(force: true);
      for (final socket in _sockets) {
        socket.destroy();
      }
    });
  }

  final ZapProviderHttpsLookup owner;
  final Uri url;
  // Private constructor; only startInvoiceCallback can set this after building
  // and validating the immutable URI. Never infer authorization from it.
  final bool approvedInvoiceCallback;
  final int generation;
  final TorProxyConfig config;
  final _sockets = <Socket>[];
  final _tasks = <ConnectionTask<Socket>>[];
  final _subClients = <HttpClient>[];
  HttpClient? _client;
  bool _cancelled = false;

  @override
  late final Future<ZapProviderLookupResponse> result;

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _client?.close(force: true);
    for (final c in _subClients) {
      c.close(force: true);
    }
    for (final task in _tasks) {
      task.cancel();
    }
    for (final socket in _sockets) {
      socket.destroy();
    }
  }

  void _check() {
    if (_cancelled ||
        owner._routing.routingGeneration != generation ||
        (owner._requireInstalled && !owner._routing.isInstalled)) {
      throw const SocketException('Provider lookup cancelled.');
    }
  }

  Future<Socket> _connect(InternetAddress address, int port) async {
    _check();
    final task = await owner._connect(address, port);
    _tasks.add(task);
    if (_cancelled) {
      task.socket.ignore();
      task.cancel();
      _check();
    }
    final socket = await task.socket;
    _sockets.add(socket);
    _check();
    return socket;
  }

  Future<InternetAddress> _proxyAddress() async {
    if (config.host.isEmpty || config.port < 1 || config.port > 65535) {
      throw const SocketException('Invalid proxy configuration.');
    }
    final literal = InternetAddress.tryParse(config.host);
    if (literal != null) return literal;
    // Only the explicitly configured proxy hostname is resolved locally.
    final values = await owner._resolveHost(config.host);
    _check();
    if (values.isEmpty || values.length > 16) {
      throw const SocketException('Proxy could not be resolved safely.');
    }
    return values.first;
  }

  List<InternetAddress> _prioritizeAddresses(List<InternetAddress> addresses) {
    final v4 = <InternetAddress>[];
    final v6 = <InternetAddress>[];
    final seen = <String>{};
    for (final addr in addresses) {
      if (!seen.add(addr.address)) continue;
      if (addr.type == InternetAddressType.IPv4) {
        v4.add(addr);
      } else if (addr.type == InternetAddressType.IPv6) {
        v6.add(addr);
      }
    }
    return <InternetAddress>[...v4, ...v6];
  }

  Future<List<InternetAddress>> _torResolve(InternetAddress proxy) async {
    final socket = await _connect(proxy, config.port);
    final reader = _SocketReader(socket);
    var fallbackViaTorDoh = false;
    try {
      socket.add(const [5, 1, 0]);
      await socket.flush();
      final greeting = await reader.read(2);
      if (greeting[0] != 5 || greeting[1] != 0) {
        throw const SocketException('Tor SOCKS authentication failed.');
      }
      final hostBytes = ascii.encode(url.host);
      if (hostBytes.isEmpty || hostBytes.length > 255) {
        throw const SocketException('Invalid provider hostname.');
      }
      socket.add([5, 0xf0, 0, 3, hostBytes.length, ...hostBytes, 0, 0]);
      await socket.flush();
      final header = await reader.read(4);
      if (header[0] != 5 || header[2] != 0) {
        throw const SocketException('Tor could not safely resolve provider.');
      }
      final rep = header[1];
      final atyp = header[3];
      if (rep == 0) {
        if (atyp == 1) {
          final address = await reader.read(4);
          await reader.read(2); // SOCKS port, unused for RESOLVE.
          _check();
          final parsed = InternetAddress.fromRawAddress(
            Uint8List.fromList(address),
            type: InternetAddressType.IPv4,
          );
          if (isPublicProviderIPv4(parsed)) {
            return <InternetAddress>[parsed];
          }
          // Orbot sets VirtualAddrNetworkIPv4 10.192.0.0/10 +
          // AutomapHostsOnResolve 1, returning synthetic 10.192.x.y IPs on
          // SOCKS5 RESOLVE (0xF0). Resolve real public A/AAAA records strictly
          // through the Tor SOCKS5 proxy via encrypted DoH instead.
          if (owner._enableDohFallback && _isOrbotVirtualAutomapIPv4(parsed)) {
            fallbackViaTorDoh = true;
          } else {
            throw const SocketException(
              'Provider resolved to an unsafe address.',
            );
          }
        } else if (atyp == 4) {
          final address = await reader.read(16);
          await reader.read(2);
          _check();
          final parsed = InternetAddress.fromRawAddress(
            Uint8List.fromList(address),
            type: InternetAddressType.IPv6,
          );
          if (isPublicProviderAddress(parsed)) {
            return <InternetAddress>[parsed];
          }
          throw const SocketException(
            'Provider resolved to an unsafe address.',
          );
        } else {
          throw const SocketException('Tor could not safely resolve provider.');
        }
      } else if (rep == 0x07 && owner._enableDohFallback) {
        // Command not supported (0x07): SOCKS5 wrapper does not implement Tor's
        // custom 0xF0 extension; resolve strictly over Tor via encrypted DoH.
        fallbackViaTorDoh = true;
      } else {
        throw const SocketException('Tor could not safely resolve provider.');
      }
    } finally {
      await reader.close();
      socket.destroy();
    }

    if (fallbackViaTorDoh) {
      final dohAddresses = await _resolveViaDoh(
        url.host,
        torProxy: proxy,
        torPort: config.port,
      );
      _check();
      if (dohAddresses.isEmpty ||
          dohAddresses.length > 16 ||
          dohAddresses.any((a) => !isPublicProviderAddress(a))) {
        throw const SocketException('Provider resolved to an unsafe address.');
      }
      return _prioritizeAddresses(dohAddresses);
    }

    throw const SocketException('Tor could not safely resolve provider.');
  }

  Future<Socket> _torConnectRaw(
    InternetAddress proxy,
    InternetAddress destination, {
    required String tlsHost,
  }) async {
    final socket = await _connect(proxy, config.port);
    final reader = _SocketReader(socket);
    var handedToTls = false;
    try {
      socket.add(const [5, 1, 0]);
      await socket.flush();
      final greeting = await reader.read(2);
      if (greeting[0] != 5 || greeting[1] != 0) {
        throw const SocketException('Tor SOCKS authentication failed.');
      }
      final ip = destination.rawAddress;
      final atyp = destination.type == InternetAddressType.IPv4
          ? 1
          : (destination.type == InternetAddressType.IPv6 ? 4 : 0);
      if (atyp == 0) {
        throw const SocketException('Unsupported destination IP family.');
      }
      socket.add([5, 1, 0, atyp, ...ip, 1, 187]); // port 443.
      await socket.flush();
      final header = await reader.read(4);
      if (header[0] != 5 || header[1] != 0 || header[2] != 0) {
        throw const SocketException('Tor SOCKS connection failed.');
      }
      switch (header[3]) {
        case 1:
          await reader.read(4);
        case 4:
          await reader.read(16);
        case 3:
          final length = (await reader.read(1)).single;
          if (length == 0) {
            throw const SocketException('Invalid Tor SOCKS address.');
          }
          await reader.read(length);
        default:
          throw const SocketException('Invalid Tor SOCKS address.');
      }
      await reader.read(2); // Bound port; never used for DNS or routing.
      if (reader.hasBuffered) {
        throw const SocketException('Unexpected Tor SOCKS response data.');
      }
      _check();
      // SecureSocket.secure detaches the socket's existing subscription. Pause
      // it so no bytes are consumed between the SOCKS and TLS handshakes.
      reader.pause();
      final secure = await SecureSocket.secure(
        socket,
        host: tlsHost,
        context: owner._securityContext,
      );
      handedToTls = true;
      _sockets.add(secure);
      _check();
      return secure;
    } finally {
      if (!handedToTls) {
        socket.destroy();
        await reader.close();
      }
    }
  }

  Future<Socket> _torConnect(
    InternetAddress proxy,
    InternetAddress destination,
  ) =>
      _torConnectRaw(proxy, destination, tlsHost: url.host);

  Future<List<InternetAddress>> _resolveViaDoh(
    String host, {
    required InternetAddress? torProxy,
    required int? torPort,
  }) async {
    _check();
    final override = owner._dohResolveOverride;
    if (override != null) {
      return override(host, torProxy: torProxy, torPort: torPort);
    }

    Object? lastError;
    for (final server in _dohServers) {
      try {
        final resolved = await _queryDohServer(
          server,
          host,
          torProxy: torProxy,
        );
        if (resolved.isNotEmpty) {
          return resolved;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError is SocketException) throw lastError;
    throw const SocketException('Encrypted DNS lookup failed.');
  }

  Future<List<InternetAddress>> _queryDohServer(
    _DohServerConfig server,
    String host, {
    required InternetAddress? torProxy,
  }) async {
    _check();
    final resolverIp = InternetAddress(server.ip);
    final dohUri = Uri.https(
      server.tlsHost,
      server.path,
      <String, String>{'name': host, 'type': 'A'},
    );

    final dohClient = HttpOverrides.runWithHttpOverrides(
      () => HttpClient(context: owner._securityContext),
      _NativeHttpOverrides(),
    );
    _subClients.add(dohClient);
    dohClient.autoUncompress = false;
    dohClient.findProxy = (_) => 'DIRECT';
    dohClient.connectionFactory = (requested, proxyHost, proxyPort) async {
      _check();
      if (proxyHost != null || proxyPort != null || requested != dohUri) {
        throw const SocketException('Unexpected DoH destination.');
      }
      final future = () async {
        if (torProxy != null) {
          return _torConnectRaw(
            torProxy,
            resolverIp,
            tlsHost: server.tlsHost,
          );
        }
        final raw = await _connect(resolverIp, 443);
        final secure = await SecureSocket.secure(
          raw,
          host: server.tlsHost,
          context: owner._securityContext,
        );
        _sockets.add(secure);
        _check();
        return secure;
      }();
      future.ignore();
      return ConnectionTask.fromSocket(future, cancel);
    };

    try {
      final req = await dohClient.getUrl(dohUri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final res = await req.close();
      _check();
      if (res.statusCode != 200) {
        throw const SocketException('DoH lookup returned non-200.');
      }
      const maxDohBytes = 16384;
      if (res.contentLength > maxDohBytes) {
        throw const SocketException('DoH response too large.');
      }
      final bytes = <int>[];
      await for (final chunk in res) {
        _check();
        if (bytes.length + chunk.length > maxDohBytes) {
          throw const SocketException('DoH response too large.');
        }
        bytes.addAll(chunk);
      }
      _check();
      final parsed = safeJsonDecode(
        utf8.decode(bytes),
        maxLength: maxDohBytes,
      );
      if (parsed is! Map || parsed['Status'] != 0) {
        throw const SocketException('DoH reported DNS resolution failure.');
      }
      final answers = parsed['Answer'];
      if (answers is! List || answers.isEmpty || answers.length > 16) {
        throw const SocketException('DoH returned no valid answers.');
      }
      final results = <InternetAddress>[];
      for (final entry in answers) {
        if (entry is! Map) continue;
        final type = entry['type'];
        final data = entry['data'];
        if (data is! String) continue;
        if (type == 1) {
          final ip = InternetAddress.tryParse(data.trim());
          if (ip == null || ip.type != InternetAddressType.IPv4) {
            throw const SocketException('Invalid DoH A record.');
          }
          results.add(ip);
        } else if (type == 28) {
          final ip = InternetAddress.tryParse(data.trim());
          if (ip == null || ip.type != InternetAddressType.IPv6) {
            throw const SocketException('Invalid DoH AAAA record.');
          }
          results.add(ip);
        }
      }
      if (results.isEmpty) {
        throw const SocketException('DoH returned no address records.');
      }
      return results;
    } finally {
      dohClient.close(force: true);
      _subClients.remove(dohClient);
    }
  }

  Future<List<InternetAddress>> _resolveClearnetDestinations() async {
    List<InternetAddress>? osAddresses;
    SocketException? osError;
    try {
      osAddresses = await owner._resolveHost(url.host);
    } on SocketException catch (e) {
      osError = e;
    }
    _check();

    if (osAddresses != null &&
        osAddresses.isNotEmpty &&
        osAddresses.length <= 16 &&
        osAddresses.every(isPublicProviderAddress)) {
      return _prioritizeAddresses(osAddresses);
    }

    final shouldTryDoh = owner._enableDohFallback &&
        (osError != null ||
            (osAddresses != null &&
                osAddresses.isNotEmpty &&
                osAddresses.length <= 16 &&
                osAddresses.every(_isSyntheticVpnDnsAddress)));

    if (shouldTryDoh) {
      final dohAddresses = await _resolveViaDoh(
        url.host,
        torProxy: null,
        torPort: null,
      );
      _check();
      if (dohAddresses.isNotEmpty &&
          dohAddresses.length <= 16 &&
          dohAddresses.every(isPublicProviderAddress)) {
        return _prioritizeAddresses(dohAddresses);
      }
    }

    if (osError != null) throw osError;
    throw const SocketException('Provider DNS has unsafe addresses.');
  }

  Future<Socket> _providerSocket() async {
    _check();
    List<InternetAddress> destinations;
    InternetAddress? proxy;
    if (config.enabled) {
      if (!owner._routing.isSupported) {
        throw const SocketException(
          'Tor proxy is unavailable on this platform.',
        );
      }
      proxy = await _proxyAddress();
      destinations = await _torResolve(proxy);
    } else {
      // Do not bypass an explicitly configured system HTTP(S) proxy.
      if (owner._environmentProxy(url).trim().toUpperCase() != 'DIRECT') {
        throw const SocketException('Unsupported system proxy.');
      }
      destinations = await _resolveClearnetDestinations();
    }
    if (destinations.isEmpty ||
        destinations.any((d) => !isPublicProviderAddress(d))) {
      throw const SocketException('Provider resolved to an unsafe address.');
    }
    _check();

    final candidates = destinations.take(3).toList(growable: false);
    Object? lastError;
    for (final destination in candidates) {
      _check();
      try {
        if (proxy != null) {
          return await _torConnect(proxy, destination);
        }
        final raw = await _connect(destination, 443);
        try {
          final secure = await SecureSocket.secure(
            raw,
            host: url.host,
            context: owner._securityContext,
          );
          _sockets.add(secure);
          _check();
          return secure;
        } catch (_) {
          raw.destroy();
          rethrow;
        }
      } catch (e) {
        lastError = e;
        if (_cancelled || owner._routing.routingGeneration != generation) {
          rethrow;
        }
      }
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, StackTrace.current);
    }
    throw const SocketException('Could not connect to provider.');
  }

  Future<ZapProviderLookupResponse> _run() async {
    _check();
    if (!approvedInvoiceCallback && !isSafeZapProviderUri(url)) {
      throw const FormatException('Unsafe provider URL.');
    }
    // This private native client avoids the global proxy override; routing is
    // enforced in the pinned factory below instead. Never use it for other URLs.
    final client = HttpOverrides.runWithHttpOverrides(
      () => HttpClient(context: owner._securityContext),
      _NativeHttpOverrides(),
    );
    _client = client;
    client.autoUncompress = false;
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (requested, proxyHost, proxyPort) async {
      _check();
      if (proxyHost != null || proxyPort != null || requested != url) {
        throw const SocketException('Unexpected provider destination.');
      }
      final future = _providerSocket();
      // HttpClient may cancel before attaching a listener.
      future.ignore();
      return ConnectionTask.fromSocket(future, cancel);
    };
    final request = await client.getUrl(url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close();
    _check();
    if (response.statusCode != 200) {
      return ZapProviderLookupResponse(
        statusCode: response.statusCode,
        body: '',
      );
    }
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    if (encoding != null && encoding.toLowerCase().trim() != 'identity') {
      throw const FormatException(
        'Compressed provider responses are unsupported.',
      );
    }
    if (response.contentLength > 16384) {
      throw const FormatException('Provider response is too large.');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      _check();
      if (bytes.length + chunk.length > 16384) {
        throw const FormatException('Provider response is too large.');
      }
      bytes.addAll(chunk);
    }
    _check();
    return ZapProviderLookupResponse(statusCode: 200, body: utf8.decode(bytes));
  }
}

/// Conservative public IPv4 classification; IPv6 is checked via
/// [isPublicProviderAddress].
@visibleForTesting
bool isPublicProviderIPv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  final a = b[0], c = b[1], d = b[2];
  if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
  if (a == 100 && c >= 64 && c <= 127) return false;
  if (a == 169 && c == 254) return false;
  if (a == 172 && c >= 16 && c <= 31) return false;
  if (a == 192 &&
      ((c == 0 && (d == 0 || d == 2)) || (c == 88 && d == 99) || c == 168)) {
    return false;
  }
  if (a == 198 && (c == 18 || c == 19 || (c == 51 && d == 100))) return false;
  if (a == 203 && c == 0 && d == 113) return false;
  return true;
}

/// Conservative public IPv4 / global unicast IPv6 / RFC 6052 Well-Known NAT64
/// classification for Lightning provider endpoints.
@visibleForTesting
bool isPublicProviderAddress(InternetAddress address) {
  if (address.type == InternetAddressType.IPv4) {
    return isPublicProviderIPv4(address);
  }
  if (address.type != InternetAddressType.IPv6) return false;
  final b = address.rawAddress;
  if (b.length != 16) return false;

  // RFC 6052 Well-Known NAT64 prefix 64:ff9b::/96 (mobile 4G/5G DNS64):
  // valid iff the embedded 32-bit IPv4 destination is itself public.
  final isWellKnownNat64 = b[0] == 0x00 &&
      b[1] == 0x64 &&
      b[2] == 0xff &&
      b[3] == 0x9b &&
      b[4] == 0 &&
      b[5] == 0 &&
      b[6] == 0 &&
      b[7] == 0 &&
      b[8] == 0 &&
      b[9] == 0 &&
      b[10] == 0 &&
      b[11] == 0;
  if (isWellKnownNat64) {
    final embedded = InternetAddress.fromRawAddress(
      Uint8List.fromList(b.sublist(12, 16)),
      type: InternetAddressType.IPv4,
    );
    return isPublicProviderIPv4(embedded);
  }

  // Require IANA global unicast 2000::/3 (rejects ::, ::1, ::ffff:0:0/96,
  // fc00::/7 ULA, fe80::/10 link-local, ff00::/8 multicast).
  if ((b[0] & 0xe0) != 0x20) return false;
  // Reject 2002::/16 (6to4).
  if (b[0] == 0x20 && b[1] == 0x02) return false;
  if (b[0] == 0x20 && b[1] == 0x01) {
    // Reject 2001:0000::/32 (Teredo).
    if (b[2] == 0x00 && b[3] == 0x00) return false;
    // Reject 2001:0002::/48 (Benchmarking).
    if (b[2] == 0x00 && b[3] == 0x02 && b[4] == 0x00 && b[5] == 0x00) {
      return false;
    }
    // Reject 2001:0db8::/32 (Documentation).
    if (b[2] == 0x0d && b[3] == 0xb8) return false;
    // Reject 2001:0010::/28 & 2001:0020::/28 (ORCHID / ORCHIDv2).
    if (b[2] == 0x00 && ((b[3] & 0xf0) == 0x10 || (b[3] & 0xf0) == 0x20)) {
      return false;
    }
  }
  return true;
}

bool _isSyntheticVpnDnsAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && b.length == 4) {
    if (b[0] == 10) return true;
    if (b[0] == 100 && (b[1] & 0xc0) == 64) return true;
    if (b[0] == 198 && (b[1] == 18 || b[1] == 19)) return true;
    return false;
  }
  if (address.type == InternetAddressType.IPv6 && b.length == 16) {
    return (b[0] & 0xfe) == 0xfc;
  }
  return false;
}

bool _isOrbotVirtualAutomapIPv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return b.length == 4 && b[0] == 10 && (b[1] & 0xc0) == 192;
}

class _SocketReader {
  _SocketReader(Socket socket) {
    _subscription = socket.listen(
      (data) {
        if (_bytes.length + data.length > 1024) {
          _error = const FormatException('Oversized SOCKS response.');
        } else {
          _bytes.addAll(data);
        }
        _waiter?.complete();
        _waiter = null;
      },
      onError: (Object error) {
        _error = error;
        _waiter?.complete();
        _waiter = null;
      },
      onDone: () {
        _closed = true;
        _waiter?.complete();
        _waiter = null;
      },
    );
  }
  late final StreamSubscription<Uint8List> _subscription;
  final List<int> _bytes = [];
  Completer<void>? _waiter;
  Object? _error;
  bool _closed = false;

  Future<List<int>> read(int length) async {
    while (_bytes.length < length) {
      if (_error != null) throw _error!;
      if (_closed) throw const SocketException('SOCKS connection closed.');
      _waiter = Completer<void>();
      await _waiter!.future;
    }
    if (_error != null) throw _error!;
    final result = _bytes.sublist(0, length);
    _bytes.removeRange(0, length);
    return result;
  }

  bool get hasBuffered => _bytes.isNotEmpty || _error != null || _closed;
  void pause() => _subscription.pause();
  Future<void> close() => _subscription.cancel();
}
