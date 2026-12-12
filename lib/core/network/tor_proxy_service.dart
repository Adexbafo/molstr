import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:socks5_proxy/socks_client.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class TorProxyConfig {
  const TorProxyConfig({
    required this.enabled,
    required this.host,
    required this.port,
  });

  static const defaults = TorProxyConfig(
    enabled: false,
    host: '127.0.0.1',
    port: 9050,
  );

  final bool enabled;
  final String host;
  final int port;

  factory TorProxyConfig.fromPreferences(SharedPreferences preferences) {
    final stored = preferences.getString(TorProxyService._preferencesKey);
    if (stored == null) return defaults;

    try {
      final value = jsonDecode(stored);
      if (value is! Map<String, dynamic> ||
          value['enabled'] is! bool ||
          value['host'] is! String ||
          value['port'] is! int) {
        throw const FormatException('Invalid saved Tor proxy settings.');
      }
      if (value['enabled'] == false) {
        return validate(
          enabled: false,
          host: value['host'] as String,
          port: value['port'] as int,
        );
      }
      return validate(
        enabled: value['enabled'] as bool,
        host: value['host'] as String,
        port: value['port'] as int,
      );
    } on FormatException {
      return const TorProxyConfig(enabled: true, host: '', port: 0);
    }
  }

  static TorProxyConfig validate({
    required bool enabled,
    required String host,
    required int port,
  }) {
    var normalizedHost = host.trim();
    if (normalizedHost.startsWith('[') && normalizedHost.endsWith(']')) {
      normalizedHost = normalizedHost.substring(1, normalizedHost.length - 1);
    }

    final isIpAddress = InternetAddress.tryParse(normalizedHost) != null;
    final isHostname = normalizedHost.length <= 253 &&
        RegExp(
          r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
          r'(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$',
        ).hasMatch(normalizedHost);
    if (!isIpAddress && !isHostname) {
      throw const FormatException('Enter a valid SOCKS5 proxy host.');
    }
    if (port < 1 || port > 65535) {
      throw const FormatException('Port must be between 1 and 65535.');
    }

    return TorProxyConfig(
      enabled: enabled,
      host: normalizedHost,
      port: port,
    );
  }

  Map<String, Object> toJson() => {
        'enabled': enabled,
        'host': host,
        'port': port,
      };
}

/// A routed WebSocket and a best-effort immediate abort for its HTTP upgrade
/// and established channel. Aborting also force-closes the owning HttpClient.
class RoutedWebSocket {
  RoutedWebSocket._(this.channel, this._abort);
  final WebSocketChannel channel;
  final void Function() _abort;
  void abort() => _abort();
}

class TorProxyService {
  TorProxyService({required SharedPreferences preferences})
      : _preferences = preferences,
        _config = TorProxyConfig.fromPreferences(preferences);

  static const _preferencesKey = 'privacy.torProxy';
  static TorProxyService? _installedService;

  final SharedPreferences _preferences;
  final List<_RegisteredHttpClient> _httpClients = [];
  final List<WeakReference<Socket>> _liveSockets = [];
  final List<WeakReference<WebSocketChannel>> _liveChannels = [];
  final Set<VoidCallback> _routingListeners = {};
  TorProxyConfig _config;
  int _generation = 0;

  TorProxyConfig get config => _config;

  /// True only while this service controls the active HTTP override in the
  /// current zone. A different or absent override must not be assumed to
  /// enforce this service's Tor policy.
  bool get isInstalled {
    final current = HttpOverrides.current;
    return identical(_installedService, this) &&
        current is _TorProxyHttpOverrides &&
        identical(current._service, this);
  }

  /// Changes whenever the active routing policy changes.
  int get routingGeneration => _generation;

  /// Callers with in-flight privacy-sensitive operations must cancel them
  /// immediately when the routing policy changes.
  void addRoutingListener(VoidCallback listener) =>
      _routingListeners.add(listener);
  void removeRoutingListener(VoidCallback listener) =>
      _routingListeners.remove(listener);

  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.iOS;

  HttpOverrides get httpOverrides => _TorProxyHttpOverrides(this);

  void install() {
    _installedService = this;
    HttpOverrides.global = httpOverrides;
  }

  /// Returns the currently installed [TorProxyService] only while it actively
  /// controls [HttpOverrides.current]. Stale references left behind if
  /// [HttpOverrides.global] was cleared or replaced are ignored.
  static TorProxyService? get activeInstalledService {
    final service = _installedService;
    if (service == null || !service.isInstalled) return null;
    return service;
  }

  /// True only when an installed, platform-supported [TorProxyService] currently
  /// has Tor SOCKS5 routing enabled.
  static bool get isTorRoutingActive {
    final service = activeInstalledService;
    return service != null && service.config.enabled && service.isSupported;
  }

  static bool _isOnionHost(String host) {
    var normalized = host.trim().toLowerCase();
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized == 'onion' || normalized.endsWith('.onion');
  }

  static WebSocketChannel connectInstalledWebSocket(Uri uri) =>
      connectInstalledCancellableWebSocket(uri).channel;

  static RoutedWebSocket connectInstalledCancellableWebSocket(Uri uri) {
    final service = activeInstalledService;
    if (service != null) {
      return service.connectCancellableWebSocket(uri);
    }
    if (_isOnionHost(uri.host)) {
      throw const SocketException(
        'Onion addresses require an installed and enabled Tor proxy.',
      );
    }
    final target = uri.hasPort
        ? uri
        : switch (uri.scheme.toLowerCase()) {
            'ws' => uri.replace(port: 80),
            'wss' => uri.replace(port: 443),
            _ => uri,
          };
    final client = _RawHttpOverrides().createHttpClient(null);
    final channel = IOWebSocketChannel.connect(target, customClient: client);
    unawaited(
      channel.ready.then<void>(
        (_) => client.close(),
        onError: (Object _) => client.close(force: true),
      ),
    );
    return RoutedWebSocket._(channel, () {
      try {
        client.close(force: true);
      } catch (_) {}
      try {
        unawaited(channel.sink.close().catchError((_) {}));
      } catch (_) {}
    });
  }

  WebSocketChannel connectWebSocket(Uri uri) =>
      connectCancellableWebSocket(uri).channel;

  RoutedWebSocket connectCancellableWebSocket(
    Uri uri, {
    SecurityContext? securityContext,
  }) {
    if (_isOnionHost(uri.host) && (!_config.enabled || !isSupported)) {
      throw const SocketException(
        'Onion addresses require an enabled Tor proxy.',
      );
    }
    // Dart's Uri gives ws/wss URLs without an explicit port a port of zero.
    // WebSocket.connect converts the URI to http/https while retaining that
    // zero; explicitly supply the WebSocket default before the conversion.
    // This preserves custom ports, paths and queries and applies equally to
    // relay, NWC and health-check connections.
    final target = uri.hasPort
        ? uri
        : switch (uri.scheme.toLowerCase()) {
            'ws' => uri.replace(port: 80),
            'wss' => uri.replace(port: 443),
            _ => uri,
          };
    final client = _RawHttpOverrides().createHttpClient(securityContext);
    _registerHttpClient(client, securityContext: securityContext);
    final channel = IOWebSocketChannel.connect(target, customClient: client);
    _liveChannels.removeWhere((reference) => reference.target == null);
    _liveChannels.add(WeakReference(channel));
    unawaited(
      channel.ready.then<void>(
        (_) => client.close(),
        onError: (Object _) => client.close(force: true),
      ),
    );
    return RoutedWebSocket._(channel, () {
      try {
        client.close(force: true);
      } catch (_) {}
      try {
        unawaited(channel.sink.close().catchError((_) {}));
      } catch (_) {}
    });
  }

  Future<TorProxyConfig> save({
    required bool enabled,
    required String host,
    required int port,
  }) async {
    final next = TorProxyConfig.validate(
      enabled: enabled,
      host: host,
      port: port,
    );
    if (next.enabled == _config.enabled &&
        next.host == _config.host &&
        next.port == _config.port) {
      return _config;
    }

    final saved = await _preferences.setString(
      _preferencesKey,
      jsonEncode(next.toJson()),
    );
    if (!saved) {
      throw StateError('Could not save Tor proxy settings.');
    }

    _config = next;
    _generation++;
    for (final listener in _routingListeners.toList()) {
      try {
        listener();
      } catch (_) {
        // One observer must not prevent enforcing the new routing policy.
      }
    }
    _refreshHttpClients();
    _closeLiveChannels();
    _closeLiveSockets();
    return next;
  }

  Future<TorProxyConfig> disable() async {
    var host = _config.host;
    var port = _config.port;
    try {
      TorProxyConfig.validate(enabled: false, host: host, port: port);
    } on FormatException {
      host = TorProxyConfig.defaults.host;
      port = TorProxyConfig.defaults.port;
    }
    return save(enabled: false, host: host, port: port);
  }

  Future<void> testConnection({required String host, required int port}) async {
    final config = TorProxyConfig.validate(
      enabled: true,
      host: host,
      port: port,
    );
    final address = await _resolveProxyAddress(config.host);
    final connectTask = await Socket.startConnect(address, config.port);
    final Socket socket;
    try {
      socket = await connectTask.socket.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      connectTask.cancel();
      rethrow;
    }
    try {
      socket.add(const [0x05, 0x01, 0x00]);
      await socket.flush().timeout(const Duration(seconds: 5));
      final response =
          await _readExact(socket, 2).timeout(const Duration(seconds: 5));
      if (response[0] != 0x05 || response[1] != 0x00) {
        throw const SocketException(
          'Proxy did not accept unauthenticated SOCKS5 connections.',
        );
      }
    } finally {
      socket.destroy();
    }
  }

  void _registerHttpClient(
    HttpClient client, {
    SecurityContext? securityContext,
  }) {
    _httpClients.removeWhere((entry) => entry.client.target == null);
    _httpClients.add(
      _RegisteredHttpClient(WeakReference(client), securityContext),
    );
    _configureHttpClient(client, securityContext: securityContext);
  }

  void _refreshHttpClients() {
    _httpClients.removeWhere((entry) => entry.client.target == null);
    for (final entry in _httpClients) {
      final client = entry.client.target;
      if (client != null) {
        _configureHttpClient(client, securityContext: entry.securityContext);
      }
    }
  }

  void _configureHttpClient(
    HttpClient client, {
    SecurityContext? securityContext,
  }) {
    if (_config.enabled && !isSupported) {
      client
        ..connectionFactory = _rejectUnsupportedProxy
        ..findProxy = _directProxy
        ..connectionTimeout = const Duration(seconds: 15);
    } else if (_config.enabled) {
      client
        ..connectionFactory = ((uri, proxyHost, proxyPort) => _connect(
              uri,
              proxyHost,
              proxyPort,
              securityContext: securityContext,
            ))
        ..findProxy = _directProxy
        ..connectionTimeout = const Duration(seconds: 15);
    } else {
      client
        ..connectionFactory = null
        ..findProxy = ((uri) {
          if (_isOnionHost(uri.host)) {
            throw const SocketException(
              'Onion addresses require an enabled Tor proxy.',
            );
          }
          return HttpClient.findProxyFromEnvironment(uri);
        })
        ..connectionTimeout = null;
    }
  }

  static Future<ConnectionTask<Socket>> _rejectUnsupportedProxy(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) {
    final failed = Future<Socket>.error(
      const SocketException('Tor SOCKS5 proxy is not supported.'),
    );
    failed.ignore();
    return Future.value(ConnectionTask.fromSocket(failed, () {}));
  }

  static String _directProxy(Uri _) => 'DIRECT';

  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort, {
    SecurityContext? securityContext,
  }) async {
    final config = _config;
    final generation = _generation;
    final ConnectionTask<Socket> task;

    if (config.enabled && !isSupported) {
      return _rejectUnsupportedProxy(uri, proxyHost, proxyPort);
    } else if (config.enabled) {
      task = await _connectThroughSocks(
        uri,
        config,
        securityContext: securityContext,
      );
    } else if (proxyHost != null && proxyPort != null) {
      task = await Socket.startConnect(proxyHost, proxyPort);
    } else {
      task = await Socket.startConnect(uri.host, uri.port);
    }

    final trackedSocket = task.socket.then((socket) {
      if (generation != _generation) {
        socket.destroy();
        throw const SocketException('Proxy settings changed during connect.');
      }
      _track(socket);
      return socket;
    });

    return ConnectionTask.fromSocket(trackedSocket, () {
      task.cancel();
      trackedSocket
          .then((socket) => socket.destroy(), onError: (Object _) {})
          .ignore();
    });
  }

  Future<ConnectionTask<Socket>> _connectThroughSocks(
    Uri uri,
    TorProxyConfig config, {
    SecurityContext? securityContext,
  }) async {
    final proxyAddress = await _resolveProxyAddress(config.host);
    final outerOverrides = IOOverrides.current;
    final rawTasks = <ConnectionTask<Socket>>[];
    final rawSockets = <Socket>[];
    var cancelled = false;

    final socketFuture = IOOverrides.runZoned(
      () => SocksTCPClient.connect(
        [ProxySettings(proxyAddress, config.port)],
        InternetAddress(uri.host, type: InternetAddressType.unix),
        uri.port,
      ),
      socketConnect: (host, port,
          {sourceAddress, sourcePort = 0, timeout}) async {
        final task = outerOverrides != null
            ? await outerOverrides.socketStartConnect(
                host,
                port,
                sourceAddress: sourceAddress,
                sourcePort: sourcePort,
              )
            : await Socket.startConnect(
                host,
                port,
                sourceAddress: sourceAddress,
                sourcePort: sourcePort,
              );
        rawTasks.add(task);
        if (cancelled) {
          task.cancel();
        }
        final socket = timeout != null
            ? await task.socket.timeout(timeout, onTimeout: () {
                task.cancel();
                throw const SocketException(
                    'SOCKS5 proxy connection timed out.');
              })
            : await task.socket;
        rawSockets.add(socket);
        if (cancelled) {
          socket.destroy();
          throw const SocketException('SOCKS5 connection cancelled.');
        }
        return socket;
      },
    ).then<Socket>((socket) async {
      if (cancelled) {
        socket.destroy();
        throw const SocketException('SOCKS5 connection cancelled.');
      }
      if (uri.scheme != 'https') return socket;
      try {
        final secure = await socket.secure(uri.host, context: securityContext);
        if (cancelled) {
          secure.destroy();
          throw const SocketException('SOCKS5 TLS connection cancelled.');
        }
        return secure;
      } catch (_) {
        socket.destroy();
        rethrow;
      }
    });

    return ConnectionTask.fromSocket(socketFuture, () {
      cancelled = true;
      for (final task in rawTasks) {
        try {
          task.cancel();
        } catch (_) {}
      }
      for (final raw in rawSockets) {
        try {
          raw.destroy();
        } catch (_) {}
      }
      socketFuture
          .then((socket) => socket.destroy(), onError: (Object _) {})
          .ignore();
    });
  }

  Future<InternetAddress> _resolveProxyAddress(String host) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return literal;

    final addresses =
        await InternetAddress.lookup(host).timeout(const Duration(seconds: 5));
    if (addresses.isEmpty) {
      throw SocketException('Could not resolve SOCKS5 proxy host "$host".');
    }
    return addresses.first;
  }

  Future<List<int>> _readExact(Socket socket, int length) async {
    final iterator = StreamIterator<Uint8List>(socket);
    final bytes = <int>[];
    try {
      while (bytes.length < length) {
        if (!await iterator.moveNext()) {
          throw const SocketException('SOCKS5 proxy closed the connection.');
        }
        bytes.addAll(iterator.current);
      }
      return bytes.take(length).toList();
    } finally {
      await iterator.cancel();
    }
  }

  void _track(Socket socket) {
    _liveSockets.removeWhere((reference) => reference.target == null);
    _liveSockets.add(WeakReference(socket));
  }

  void _closeLiveChannels() {
    _liveChannels.removeWhere((reference) => reference.target == null);
    for (final reference in _liveChannels) {
      reference.target?.sink.close().ignore();
    }
    _liveChannels.clear();
  }

  void _closeLiveSockets() {
    for (final reference in _liveSockets) {
      reference.target?.destroy();
    }
    _liveSockets.clear();
  }
}

class _RawHttpOverrides extends HttpOverrides {}

class _RegisteredHttpClient {
  const _RegisteredHttpClient(this.client, this.securityContext);

  final WeakReference<HttpClient> client;
  final SecurityContext? securityContext;
}

class _TorProxyHttpOverrides extends HttpOverrides {
  _TorProxyHttpOverrides(this._service);

  final TorProxyService _service;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    _service._registerHttpClient(client, securityContext: context);
    return client;
  }
}
