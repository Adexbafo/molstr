import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../network/tor_proxy_service.dart';
import 'relay_url_policy.dart';

const int maxRemoteHttpsUrlLength = 2048;
const int maxConfiguredServerUrlLength = 512;

final RegExp _controlOrWhitespace = RegExp(r'[\x00-\x20\x7f]');
final RegExp _dnsLabelPattern =
    RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final RegExp _alphaTldPattern = RegExp(r'^[a-z]{2,63}$');

const Set<String> _blockedInternalExactHosts = <String>{
  'localhost',
  'localhost.localdomain',
  'broadcasthost',
  'local',
  'internal',
  'intranet',
  'lan',
  'corp',
  'home',
  'home.arpa',
};

const List<String> _blockedInternalSuffixes = <String>[
  '.localhost',
  '.localdomain',
  '.local',
  '.internal',
  '.intranet',
  '.home.arpa',
  '.lan',
  '.corp',
  '.home',
];

bool _hasExplicitZeroOrEmptyPort(String trimmed) {
  final schemeEnd = trimmed.indexOf('://');
  if (schemeEnd < 0) return false;
  final rest = trimmed.substring(schemeEnd + 3);
  final slash = rest.indexOf('/');
  final query = rest.indexOf('?');
  var authEnd = rest.length;
  if (slash >= 0 && slash < authEnd) authEnd = slash;
  if (query >= 0 && query < authEnd) authEnd = query;
  final rawAuthority = rest.substring(0, authEnd);
  final bracketClose = rawAuthority.lastIndexOf(']');
  final colon = rawAuthority.lastIndexOf(':');
  if (colon < 0 || colon < bracketClose) return false;
  final portStr = rawAuthority.substring(colon + 1);
  return portStr.isEmpty || int.tryParse(portStr) == 0;
}

bool _looksLikeNumericOrIpLiteral(String host) {
  if (host.isEmpty) return true;
  if (host.contains(':')) return true;
  if (InternetAddress.tryParse(host) != null) return true;
  final parts = host.split('.');
  if (parts.every((part) =>
      part.isNotEmpty &&
      RegExp(r'^(?:0x[0-9a-f]+|[0-9]+)$', caseSensitive: false)
          .hasMatch(part))) {
    return true;
  }
  return false;
}

bool _isSafePublicHttpsHost(String rawHost, {required bool allowOnion}) {
  final host = rawHost.trim().toLowerCase();
  if (host.isEmpty || host.length > 253) return false;
  if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
    return false;
  }
  if (_looksLikeNumericOrIpLiteral(host)) return false;
  if (_blockedInternalExactHosts.contains(host)) return false;
  for (final suffix in _blockedInternalSuffixes) {
    if (host.endsWith(suffix)) return false;
  }

  final labels = host.split('.');
  if (labels.length < 2) return false;
  for (final label in labels) {
    if (!_dnsLabelPattern.hasMatch(label)) return false;
  }

  final tld = labels.last;
  if (tld == 'onion') {
    return allowOnion && labels.length >= 2;
  }
  if (!_alphaTldPattern.hasMatch(tld) && !tld.startsWith('xn--')) {
    return false;
  }
  return true;
}

/// Validates and canonicalizes an untrusted remote `https://` URL (used for
/// NIP-05 endpoints, remote media previews, Blossom response URLs, and game
/// links). Rejects cleartext `http://`, IPv4/IPv6 literals, numeric aliases,
/// internal/mDNS hostnames, credentials, `#fragments`, port `:0`, and clearnet
/// `.onion` hosts when [allowOnion] is false.
String normalizeRemoteHttpsUrl(
  String input, {
  required bool allowOnion,
  int maxLength = maxRemoteHttpsUrlLength,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('HTTPS URL cannot be empty.');
  }
  if (trimmed.length > maxLength) {
    throw const FormatException('HTTPS URL is too long.');
  }
  if (_controlOrWhitespace.hasMatch(trimmed)) {
    throw const FormatException(
      'HTTPS URL contains invalid control or whitespace characters.',
    );
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
    throw const FormatException('Invalid HTTPS URL.');
  }
  if (uri.scheme.toLowerCase() != 'https') {
    throw const FormatException('Remote URLs must use https://.');
  }
  if (uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const FormatException(
      'HTTPS URL must not include credentials or #fragments.',
    );
  }
  if (_hasExplicitZeroOrEmptyPort(trimmed) ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException('HTTPS port must be between 1 and 65535.');
  }

  final host = uri.host.toLowerCase();
  if (!_isSafePublicHttpsHost(host, allowOnion: allowOnion)) {
    if (isOnionRelayHost(host) && !allowOnion) {
      throw const FormatException(
        'Enable the Tor SOCKS5 proxy before using .onion endpoints.',
      );
    }
    throw const FormatException(
      'URL must use a public hostname (not localhost or a private IP).',
    );
  }

  final portPart = (uri.hasPort && uri.port != 443) ? ':${uri.port}' : '';
  final normalizedPath = uri.path.isEmpty ? '' : uri.path;
  final queryPart = uri.hasQuery ? '?${uri.query}' : '';
  final canonical = 'https://$host$portPart$normalizedPath$queryPart';
  if (canonical.length > maxLength) {
    throw const FormatException('HTTPS URL is too long.');
  }
  return canonical;
}

String? tryNormalizeRemoteHttpsUrl(
  String? input, {
  required bool allowOnion,
  int maxLength = maxRemoteHttpsUrlLength,
}) {
  if (input == null) return null;
  try {
    return normalizeRemoteHttpsUrl(
      input,
      allowOnion: allowOnion,
      maxLength: maxLength,
    );
  } on FormatException {
    return null;
  }
}

/// Returns true iff [raw] is a safe `https://` media URL for `Image.network`
/// under the current Tor routing posture.
bool isSafeRemoteMediaUrl(String? raw, {bool? allowOnion}) {
  return tryNormalizeRemoteHttpsUrl(
        raw,
        allowOnion: allowOnion ?? TorProxyService.isTorRoutingActive,
      ) !=
      null;
}

/// Validates and canonicalizes a user-configured HTTP(S) media server URL
/// (such as a Blossom server). Allows `http://` strictly for explicit loopback
/// (`localhost`, `127.0.0.1`, `[::1]`) when [allowLoopbackHttp] is true, and
/// gates `.onion` servers on [allowOnion].
String normalizeConfiguredHttpsServerUrl(
  String input, {
  required bool allowOnion,
  bool allowLoopbackHttp = true,
  int maxLength = maxConfiguredServerUrlLength,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Server URL cannot be empty.');
  }
  if (trimmed.length > maxLength) {
    throw const FormatException('Server URL is too long.');
  }
  if (_controlOrWhitespace.hasMatch(trimmed)) {
    throw const FormatException(
      'Server URL contains invalid control or whitespace characters.',
    );
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
    throw const FormatException('Invalid server URL.');
  }
  if (uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const FormatException(
      'Server URL must not include credentials or #fragments.',
    );
  }
  if (_hasExplicitZeroOrEmptyPort(trimmed) ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException('Server port must be between 1 and 65535.');
  }

  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final isLoopback =
      host == 'localhost' || host == '127.0.0.1' || host == '::1';

  if (scheme == 'http') {
    if (!allowLoopbackHttp || !isLoopback) {
      throw const FormatException(
        'Remote servers must use https:// (http:// is only allowed for localhost).',
      );
    }
    final formattedHost = host.contains(':') ? '[$host]' : host;
    final portPart = (uri.hasPort && uri.port != 80) ? ':${uri.port}' : '';
    final normalizedPath = uri.path == '/' ? '' : uri.path;
    final queryPart = uri.hasQuery ? '?${uri.query}' : '';
    return 'http://$formattedHost$portPart$normalizedPath$queryPart';
  }

  if (scheme != 'https') {
    throw const FormatException('Server URL must start with https://.');
  }

  return normalizeRemoteHttpsUrl(
    trimmed,
    allowOnion: allowOnion,
    maxLength: maxLength,
  );
}

class BoundedHttpResponse {
  const BoundedHttpResponse({
    required this.statusCode,
    required this.bodyBytes,
  });

  final int statusCode;
  final Uint8List bodyBytes;

  String get bodyUtf8 => utf8.decode(bodyBytes, allowMalformed: true);
}

/// Diagnostic checkpoints, not proof of how many request bytes reached a host.
enum BoundedHttpPhase { openingRequest, sendingRequest, readingResponse }

/// Performs an outbound HTTP(S) request with:
/// - `followRedirects = false` (blocks redirect-based SSRF / NIP-05 spoofing /
///   Authorization header forwarding),
/// - bounded response body ([maxBytes]) enforced before buffering in memory,
/// - `TorProxyService` routing-generation continuity (aborts mid-flight sockets
///   immediately if Tor routing changes).
Future<BoundedHttpResponse> fetchBoundedHttpBytes(
  Uri uri, {
  String method = 'GET',
  Map<String, String>? headers,
  List<int>? body,
  int maxBytes = 65536,
  Duration timeout = const Duration(seconds: 10),
  bool allowLoopbackHttp = false,
  HttpClient Function()? clientFactory,
  void Function(BoundedHttpPhase phase)? onPhase,
}) async {
  if (maxBytes <= 0) {
    throw const FormatException('Invalid HTTP response byte limit.');
  }
  if (timeout <= Duration.zero) {
    throw const FormatException('Invalid HTTP timeout.');
  }

  final torService = TorProxyService.activeInstalledService;
  final allowOnion = TorProxyService.isTorRoutingActive;
  final canonical = normalizeConfiguredHttpsServerUrl(
    uri.toString(),
    allowOnion: allowOnion,
    allowLoopbackHttp: allowLoopbackHttp,
    maxLength: maxRemoteHttpsUrlLength,
  );
  final validatedUri = Uri.parse(canonical);

  final initialGen = torService?.routingGeneration;
  var routingChanged = false;
  final client = clientFactory != null ? clientFactory() : HttpClient();

  void Function()? listener;
  if (torService != null) {
    listener = () {
      if (torService.routingGeneration != initialGen) {
        routingChanged = true;
        client.close(force: true);
      }
    };
    torService.addRoutingListener(listener);
  }

  void checkRouting() {
    if (routingChanged ||
        (torService != null && torService.routingGeneration != initialGen)) {
      throw const SocketException('HTTP routing policy changed.');
    }
  }

  try {
    return await (() async {
      checkRouting();
      onPhase?.call(BoundedHttpPhase.openingRequest);
      final request = await client.openUrl(method.toUpperCase(), validatedUri);
      request.followRedirects = false;
      request.maxRedirects = 0;
      if (headers != null) {
        headers.forEach(request.headers.set);
      }
      onPhase?.call(BoundedHttpPhase.sendingRequest);
      if (body != null && body.isNotEmpty) {
        request.contentLength = body.length;
        request.add(body);
      }

      final response = await request.close();
      checkRouting();
      onPhase?.call(BoundedHttpPhase.readingResponse);

      if (response.contentLength > maxBytes) {
        throw const FormatException(
          'HTTP response exceeds maximum allowed size.',
        );
      }

      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        checkRouting();
        if (builder.length + chunk.length > maxBytes) {
          throw const FormatException(
            'HTTP response exceeds maximum allowed size.',
          );
        }
        builder.add(chunk);
      }
      checkRouting();
      return BoundedHttpResponse(
        statusCode: response.statusCode,
        bodyBytes: builder.takeBytes(),
      );
    })()
        .timeout(timeout);
  } finally {
    if (torService != null && listener != null) {
      torService.removeRoutingListener(listener);
    }
    client.close(force: true);
  }
}
