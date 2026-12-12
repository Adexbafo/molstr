import 'dart:io';

/// Maximum byte/character length accepted for any Nostr relay URL.
const int kMaxRelayUrlLength = 256;

final RegExp _controlOrWhitespace = RegExp(r'[\x00-\x20\x7f]');
final RegExp _dnsLabelPattern =
    RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final RegExp _alphaTldPattern = RegExp(r'^[a-z]{2,63}$');

/// Dart's `Uri` treats `:0` on `ws://` / `wss://` as `hasPort == false` and
/// omits `:0` from `uri.authority`; inspect the raw authority before `Uri`
/// normalization so `:0`, `:00`, and trailing `:` are always rejected.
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

/// Returns true when [host] targets Tor's `.onion` namespace (including
/// trailing-dot FQDN forms such as `example.onion.`).
bool isOnionRelayHost(String host) {
  var normalized = host.trim().toLowerCase();
  while (normalized.endsWith('.')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized == 'onion' || normalized.endsWith('.onion');
}

bool _isReservedLocalOrInternalHost(String host) {
  return host == 'localhost' ||
      host.endsWith('.localhost') ||
      host == 'local' ||
      host.endsWith('.local') ||
      host == 'internal' ||
      host.endsWith('.internal') ||
      host == 'home.arpa' ||
      host.endsWith('.home.arpa') ||
      host == 'lan' ||
      host.endsWith('.lan') ||
      host == 'localdomain' ||
      host.endsWith('.localdomain') ||
      host == 'invalid' ||
      host.endsWith('.invalid');
}

bool _isValidRemoteRelayHost(
  String rawHost, {
  required bool allowOnion,
}) {
  final host = rawHost.toLowerCase();
  if (host.isEmpty ||
      host.length > 253 ||
      host.startsWith('.') ||
      host.endsWith('.') ||
      host.contains('..') ||
      host.contains(':')) {
    return false;
  }
  if (isOnionRelayHost(host)) {
    if (!allowOnion) return false;
  } else if (_isReservedLocalOrInternalHost(host)) {
    return false;
  }
  if (InternetAddress.tryParse(host) != null) {
    return false;
  }

  final labels = host.split('.');
  if (labels.length < 2) return false;
  for (final label in labels) {
    if (!_dnsLabelPattern.hasMatch(label)) return false;
  }
  // Requiring an alphabetic TLD also rejects shorthand/decimal/octal/hex IPv4
  // encodings such as 127.1, 2130706433, or 0x7f.0x00.0x00.0x01.
  final tld = labels.last;
  if (!_alphaTldPattern.hasMatch(tld)) return false;
  if (tld == 'onion' && !allowOnion) return false;
  return true;
}

/// Validates and canonicalizes a remote `wss://` relay URL suitable for public
/// or peer-supplied relay lists (NIP-65 kind 10002, NIP-17 kind 10050, NIP-46
/// bunker relays, global discovery relays).
///
/// Rejects cleartext `ws://`, IP literals (IPv4/IPv6/numeric), `localhost`,
/// mDNS/internal suffixes (`.local`, `.internal`, `.home.arpa`, `.lan`),
/// credentials, `#fragments`, control/whitespace characters, oversized URLs,
/// and `.onion` hosts unless [allowOnion] is true.
String normalizeRemoteRelayUrl(
  String input, {
  required bool allowOnion,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Enter a relay URL.');
  }
  if (trimmed.length > kMaxRelayUrlLength ||
      _controlOrWhitespace.hasMatch(trimmed)) {
    throw const FormatException('Invalid relay URL.');
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
    throw const FormatException('Invalid relay URL.');
  }
  if (uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const FormatException(
      'Relay URL must not include credentials or #fragments.',
    );
  }
  if (uri.scheme.toLowerCase() != 'wss') {
    throw const FormatException('Remote relays must use wss://.');
  }
  if (_hasExplicitZeroOrEmptyPort(trimmed) ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException('Relay port must be between 1 and 65535.');
  }
  if (!_isValidRemoteRelayHost(uri.host, allowOnion: allowOnion)) {
    if (isOnionRelayHost(uri.host) && !allowOnion) {
      throw const FormatException(
        'Onion relays require Tor proxy to be enabled.',
      );
    }
    throw const FormatException(
      'Relay host must be a valid public domain name.',
    );
  }

  final host = uri.host.toLowerCase();
  final portPart = (uri.hasPort && uri.port != 443) ? ':${uri.port}' : '';
  final normalizedPath = uri.path == '/' ? '' : uri.path;
  final queryPart = uri.hasQuery ? '?${uri.query}' : '';
  return 'wss://$host$portPart$normalizedPath$queryPart';
}

/// Non-throwing wrapper around [normalizeRemoteRelayUrl] for untrusted tags.
String? tryNormalizeRemoteRelayUrl(
  String input, {
  required bool allowOnion,
}) {
  try {
    return normalizeRemoteRelayUrl(input, allowOnion: allowOnion);
  } on FormatException {
    return null;
  }
}

/// Validates and canonicalizes a locally configured relay URL.
///
/// Permits remote `wss://` domain relays (and `.onion` when [allowOnion] is
/// true) plus explicit `ws://` loopback (`localhost`, `127.0.0.1`, `[::1]`)
/// when [allowLoopbackWs] is true for local relays and test harnesses.
/// Rejects private/link-local/public IP literals over `wss://`, internal DNS
/// suffixes, credentials, `#fragments`, and control characters.
String normalizeConfiguredRelayUrl(
  String input, {
  bool allowLoopbackWs = true,
  bool allowOnion = true,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Enter a relay URL.');
  }
  if (trimmed.length > kMaxRelayUrlLength ||
      _controlOrWhitespace.hasMatch(trimmed)) {
    throw const FormatException('Invalid relay URL.');
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
    throw const FormatException('Invalid relay URL.');
  }
  if (uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const FormatException(
      'Relay URL must not include credentials or #fragments.',
    );
  }
  if (_hasExplicitZeroOrEmptyPort(trimmed) ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException('Relay port must be between 1 and 65535.');
  }

  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final isLoopback =
      host == 'localhost' || host == '127.0.0.1' || host == '::1';

  if (scheme == 'ws') {
    if (!allowLoopbackWs || !isLoopback) {
      throw const FormatException(
        'Use wss:// for remote relays (ws:// is only allowed for localhost).',
      );
    }
    final formattedHost = host.contains(':') ? '[$host]' : host;
    final portPart = (uri.hasPort && uri.port != 80) ? ':${uri.port}' : '';
    final normalizedPath = uri.path == '/' ? '' : uri.path;
    final queryPart = uri.hasQuery ? '?${uri.query}' : '';
    return 'ws://$formattedHost$portPart$normalizedPath$queryPart';
  }

  if (scheme == 'wss') {
    return normalizeRemoteRelayUrl(trimmed, allowOnion: allowOnion);
  }

  throw const FormatException(
    'Use wss:// for remote relays (ws:// is only allowed for localhost).',
  );
}

String? tryNormalizeConfiguredRelayUrl(
  String input, {
  bool allowLoopbackWs = true,
  bool allowOnion = true,
}) {
  try {
    return normalizeConfiguredRelayUrl(
      input,
      allowLoopbackWs: allowLoopbackWs,
      allowOnion: allowOnion,
    );
  } on FormatException {
    return null;
  }
}

/// Returns the canonical target URL if [input] is safe to connect to under the
/// current [torEnabled] routing state, or `null` if the connection must be
/// refused before any DNS lookup or socket creation.
String? tryNormalizeConnectableRelayUrl(
  String input, {
  required bool torEnabled,
  bool allowLoopbackWs = true,
}) {
  return tryNormalizeConfiguredRelayUrl(
    input,
    allowLoopbackWs: allowLoopbackWs,
    allowOnion: torEnabled,
  );
}
