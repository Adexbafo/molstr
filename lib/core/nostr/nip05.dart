import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../network/tor_proxy_service.dart';
import 'http_url_policy.dart';
import 'safe_json.dart';

final RegExp _nip05LocalPartPattern = RegExp(r'^[a-z0-9._-]{1,64}$');
final RegExp _hex64Pattern = RegExp(r'^[0-9a-f]{64}$');

class Nip05Verifier {
  Nip05Verifier._();
  static final Nip05Verifier instance = Nip05Verifier._();

  static const cachePrefix = 'nip05v3.';
  static const int maxResponseBytes = 65536;

  final _inFlight = <String, Future<bool>>{};

  @visibleForTesting
  HttpClient Function()? debugHttpClientFactory;

  Future<bool> verify(String identifier, String pubkeyHex) {
    final normalizedPubkey = pubkeyHex.trim().toLowerCase();
    final trimmedIdentifier = identifier.trim();
    final key = '${trimmedIdentifier.toLowerCase()}|$normalizedPubkey';
    return _inFlight.putIfAbsent(
      key,
      () => _verify(key, trimmedIdentifier, normalizedPubkey).whenComplete(() {
        _inFlight.remove(key);
      }),
    );
  }

  Future<bool> _verify(String key, String identifier, String pubkeyHex) async {
    if (!_hex64Pattern.hasMatch(pubkeyHex)) {
      return false;
    }

    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('$cachePrefix$key');

    if (cached != null) {
      try {
        final map = safeJsonDecode(cached) as Map<String, dynamic>;
        final ts = (map['ts'] as num?)?.toInt() ?? 0;
        final fresh = DateTime.now().millisecondsSinceEpoch - ts <
            const Duration(days: 7).inMilliseconds;
        if (fresh) return map['ok'] == true;
      } catch (_) {}
    }

    final at = identifier.lastIndexOf('@');
    if (at <= 0 || at >= identifier.length - 1 || identifier.length > 320) {
      return false;
    }

    final name = identifier.substring(0, at).toLowerCase();
    final domain = identifier.substring(at + 1).toLowerCase();
    if (!_nip05LocalPartPattern.hasMatch(name)) {
      return false;
    }

    final rawEndpoint =
        'https://$domain/.well-known/nostr.json?name=${Uri.encodeQueryComponent(name)}';
    final normalizedUrl = tryNormalizeRemoteHttpsUrl(
      rawEndpoint,
      allowOnion: TorProxyService.isTorRoutingActive,
    );
    if (normalizedUrl == null) {
      // Do not cache policy rejections (e.g. .onion while Tor is off) so
      // enabling Tor later can verify without stale negative cache poisoning.
      return false;
    }

    var ok = false;
    var authoritativeResponse = false;

    try {
      final res = await fetchBoundedHttpBytes(
        Uri.parse(normalizedUrl),
        maxBytes: maxResponseBytes,
        timeout: const Duration(seconds: 8),
        allowLoopbackHttp: false,
        clientFactory: debugHttpClientFactory,
      );

      // NIP-05 explicitly forbids following HTTP redirects on
      // /.well-known/nostr.json. Any 3xx response is treated as an
      // authoritative failure; 200 is parsed and checked; 404 is authoritative
      // negative; transient 5xx / network errors are not cached for 7 days.
      if (res.statusCode == 200) {
        authoritativeResponse = true;
        final body = safeJsonDecode(res.bodyUtf8, maxLength: maxResponseBytes);
        final names = body is Map ? body['names'] : null;
        if (names is Map) {
          for (final entry in names.entries) {
            final entryName = entry.key;
            final value = entry.value;
            if (entryName is String &&
                entryName.toLowerCase() == name &&
                value is String) {
              final normalizedValue = value.trim().toLowerCase();
              ok = _hex64Pattern.hasMatch(normalizedValue) &&
                  normalizedValue == pubkeyHex;
              break;
            }
          }
        }
      } else if (res.statusCode >= 300 && res.statusCode < 500) {
        authoritativeResponse = true;
        ok = false;
      }
    } catch (_) {
      // Network error, timeout, oversized body, or Tor routing change: fail
      // closed without poisoning the 7-day cache.
      return false;
    }

    if (authoritativeResponse) {
      await prefs.setString(
        '$cachePrefix$key',
        jsonEncode({'ok': ok, 'ts': DateTime.now().millisecondsSinceEpoch}),
      );
    }
    return ok;
  }
}
