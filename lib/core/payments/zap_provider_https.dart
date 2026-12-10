import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'zap_provider_resolver.dart';

typedef _ResolveHost = Future<List<InternetAddress>> Function(String host);
typedef _Connect = Future<ConnectionTask<Socket>> Function(
    InternetAddress address, int port);

/// HTTPS transport for provider discovery. The app does not yet call it:
/// receipt display remains disabled until invoice signatures and the complete
/// verification chain are implemented and reviewed.
///
/// For now only globally routable IPv4 destinations are supported. With Tor,
/// DNS is resolved via Tor's SOCKS RESOLVE extension, then the validated IP is
/// sent in a separate SOCKS CONNECT. Unsupported proxies fail closed.
class ZapProviderHttpsLookup implements ZapProviderLookup {
  ZapProviderHttpsLookup({required TorProxyService routing})
      : _routing = routing,
        _resolveHost = _systemResolve,
        _connect = _systemConnect,
        _securityContext = null,
        _environmentProxy = _systemProxy;

  /// Test hooks must never be used by application code. Production always uses
  /// the system trust store, actual destination IP, and system DNS or Tor.
  @visibleForTesting
  ZapProviderHttpsLookup.forTesting({
    required TorProxyService routing,
    required Future<List<InternetAddress>> Function(String host) resolveHost,
    required Future<ConnectionTask<Socket>> Function(
            InternetAddress address, int port)
        connect,
    required SecurityContext? securityContext,
    required String Function(Uri url) environmentProxy,
  })  : _routing = routing,
        _resolveHost = resolveHost,
        _connect = connect,
        _securityContext = securityContext,
        _environmentProxy = environmentProxy;

  final TorProxyService _routing;
  final _ResolveHost _resolveHost;
  final _Connect _connect;
  final SecurityContext? _securityContext;
  final String Function(Uri) _environmentProxy;

  @override
  ZapProviderLookupOperation start(Uri url) => _HttpsOperation(this, url);

  /// Experimental transport for a user-initiated LNURL invoice callback.
  /// This validates the destination shape, but does not authenticate the
  /// profile, the LNURL response, the request, the invoice or the payee.
  /// It is not connected to the production zap UI or NWC. The caller must
  /// bound time/concurrency, cancel stalled work and recheck routing/profile
  /// freshness before use. The full URI contains the signed request; never log
  /// it. The callback host may differ from the Lightning-address host and will
  /// receive the signed request and the user's IP address (or Tor exit IP).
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

  static Future<List<InternetAddress>> _systemResolve(String host) =>
      InternetAddress.lookup(host, type: InternetAddressType.IPv4);
  static Future<ConnectionTask<Socket>> _systemConnect(
          InternetAddress address, int port) =>
      Socket.startConnect(address, port);
  static String _systemProxy(Uri url) => HttpOverrides.runWithHttpOverrides(
      () => HttpClient.findProxyFromEnvironment(url), _NativeHttpOverrides());
}

/// Builds a bounded callback request URL. This checks URL shape only: the
/// caller must independently validate the signed request and recipient profile.
/// DNS/IP safety, TLS, redirect and Tor policy are enforced only by the
/// transport, not this builder. Never use the returned URL for logging.
@visibleForTesting
Uri buildZapInvoiceCallbackUri({
  required Uri callback,
  required int amountMsats,
  required String requestJson,
}) {
  try {
    if (!_safeInvoiceCallback(callback) ||
        amountMsats <= 0 ||
        amountMsats > 2100000000000000000 ||
        requestJson.isEmpty ||
        requestJson.length > 16384 ||
        utf8.encode(requestJson).length > 16384) {
      throw const FormatException('Invalid invoice callback request.');
    }
    final existing = callback.queryParametersAll;
    if (existing.keys.any((key) =>
        key.toLowerCase() == 'amount' || key.toLowerCase() == 'nostr')) {
      throw const FormatException('Conflicting invoice callback parameters.');
    }
    final url = callback.replace(queryParameters: <String, dynamic>{
      ...existing,
      'amount': amountMsats.toString(),
      'nostr': requestJson,
    });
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

bool _safeInvoiceCallback(Uri callback) {
  if (callback.scheme != 'https' ||
      !callback.hasAuthority ||
      callback.userInfo.isNotEmpty ||
      callback.hasFragment ||
      (callback.hasPort && callback.port != 443) ||
      callback.toString().length > 2048 ||
      callback.path.length > 1024 ||
      callback.query.length > 1024) {
    return false;
  }
  // Reuse the conservative hostname rules. This is not a DNS safety check.
  final hostnameProbe = Uri.https(callback.host, '/.well-known/lnurlp/check');
  if (!isSafeZapProviderUri(hostnameProbe)) return false;
  bool hasControl(String value) =>
      value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
  if (callback.pathSegments.any((segment) =>
          segment == '.' || segment == '..' || hasControl(segment)) ||
      hasControl(callback.host)) {
    return false;
  }
  final entries = callback.queryParametersAll;
  if (entries.length > 32) return false;
  for (final entry in entries.entries) {
    if (entry.value.length > 8 ||
        hasControl(entry.key) ||
        entry.value.any(hasControl)) {
      return false;
    }
  }
  return true;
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
  HttpClient? _client;
  bool _cancelled = false;

  @override
  late final Future<ZapProviderLookupResponse> result;

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _client?.close(force: true);
    for (final task in _tasks) {
      task.cancel();
    }
    for (final socket in _sockets) {
      socket.destroy();
    }
  }

  void _check() {
    if (_cancelled || owner._routing.routingGeneration != generation) {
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

  Future<InternetAddress> _torResolve(InternetAddress proxy) async {
    final socket = await _connect(proxy, config.port);
    final reader = _SocketReader(socket);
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
      // IPv6-only results are deliberately unsupported rather than guessed.
      if (header[0] != 5 ||
          header[1] != 0 ||
          header[2] != 0 ||
          header[3] != 1) {
        throw const SocketException('Tor could not safely resolve provider.');
      }
      final address = await reader.read(4);
      await reader.read(2); // SOCKS port, unused for RESOLVE.
      _check();
      return InternetAddress.fromRawAddress(Uint8List.fromList(address));
    } finally {
      await reader.close();
      socket.destroy();
    }
  }

  Future<Socket> _torConnect(
      InternetAddress proxy, InternetAddress destination) async {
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
      socket.add([5, 1, 0, 1, ...ip, 1, 187]); // IPv4 and port 443.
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
      final secure = await SecureSocket.secure(socket,
          host: url.host, context: owner._securityContext);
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

  Future<Socket> _providerSocket() async {
    _check();
    InternetAddress destination;
    InternetAddress? proxy;
    if (config.enabled) {
      if (!owner._routing.isSupported) {
        throw const SocketException(
            'Tor proxy is unavailable on this platform.');
      }
      proxy = await _proxyAddress();
      destination = await _torResolve(proxy);
    } else {
      // Do not bypass an explicitly configured system HTTP(S) proxy.
      if (owner._environmentProxy(url).trim().toUpperCase() != 'DIRECT') {
        throw const SocketException('Unsupported system proxy.');
      }
      final addresses = await owner._resolveHost(url.host);
      _check();
      if (addresses.isEmpty ||
          addresses.length > 16 ||
          addresses.any((a) => !isPublicProviderIPv4(a))) {
        throw const SocketException('Provider DNS has unsafe addresses.');
      }
      destination = addresses.first;
    }
    if (!isPublicProviderIPv4(destination)) {
      throw const SocketException('Provider resolved to an unsafe address.');
    }
    _check();

    if (proxy != null) {
      // SOCKS CONNECT uses only the already-vetted IPv4 address.
      return _torConnect(proxy, destination);
    }
    final raw = await _connect(destination, 443);
    final secure = await SecureSocket.secure(raw,
        host: url.host, context: owner._securityContext);
    _sockets.add(secure);
    _check();
    return secure;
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
        _NativeHttpOverrides());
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
          statusCode: response.statusCode, body: '');
    }
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    if (encoding != null && encoding.toLowerCase().trim() != 'identity') {
      throw const FormatException(
          'Compressed provider responses are unsupported.');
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

/// Conservative public IPv4 classification; IPv6 is deliberately unsupported.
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

class _SocketReader {
  _SocketReader(Socket socket) {
    _subscription = socket.listen((data) {
      if (_bytes.length + data.length > 1024) {
        _error = const FormatException('Oversized SOCKS response.');
      } else {
        _bytes.addAll(data);
      }
      _waiter?.complete();
      _waiter = null;
    }, onError: (Object error) {
      _error = error;
      _waiter?.complete();
      _waiter = null;
    }, onDone: () {
      _closed = true;
      _waiter?.complete();
      _waiter = null;
    });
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
