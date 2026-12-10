import 'dart:async';

import 'package:flutter/foundation.dart';

import '../nostr/nostr_event.dart';
import '../nostr/safe_json.dart';

/// A transport operation must abort its underlying network request when
/// cancelled and complete [result], even when cancellation fails. Production
/// implementations MUST enforce Tor policy, DNS/IP pinning and SSRF protection,
/// HTTPS certificate verification, no redirects, bounded response size, and
/// must not fall back to direct connections.
abstract interface class ZapProviderLookup {
  ZapProviderLookupOperation start(Uri url);
}

abstract interface class ZapProviderLookupOperation {
  Future<ZapProviderLookupResponse> get result;
  void cancel();
}

class ZapProviderLookupResponse {
  const ZapProviderLookupResponse(
      {required this.statusCode, required this.body});
  final int statusCode;
  final String body;
}

Duration Function() _newMonotonicClock() {
  final stopwatch = Stopwatch()..start();
  return () => stopwatch.elapsed;
}

class _ProviderCacheEntry {
  const _ProviderCacheEntry(this.key, this.observedAt, this.expiresAt,
      this.observedTick, this.expiresTick);
  final String? key;
  final DateTime observedAt;
  final DateTime expiresAt;
  final Duration observedTick;
  final Duration expiresTick;
}

/// A cached provider assertion with its original, non-sliding expiry.
/// This is not evidence of a globally current profile or independent payment.
class ZapProviderResolution {
  const ZapProviderResolution._(
      this.key, this.profileId, this.routingGeneration, this._entry);
  final String key;
  final String profileId;
  final int routingGeneration;
  final _ProviderCacheEntry _entry;
  DateTime get observedAt => _entry.observedAt;
  DateTime get expiresAt => _entry.expiresAt;
}

/// Bounded orchestration for a provider transport. This class alone does not
/// implement HTTPS, Tor or SSRF protection. Do not wire it into zap totals,
/// notifications or payments until the complete transport and signed BOLT11
/// verification are reviewed and integrated together. The routing
/// generation must change whenever proxy/privacy settings change; the transport
/// must itself stop any requests already in progress when that happens.
///
/// Each input must be the latest verified kind-0 profile the caller observed
/// for the requested recipient. Relays can omit a newer profile, and a current
/// provider key does not establish who signed historical receipts.
class ZapProviderResolver {
  ZapProviderResolver({
    required ZapProviderLookup lookup,
    required int Function() routingGeneration,
    this.successTtl = const Duration(minutes: 10),
    this.failureTtl = const Duration(seconds: 30),
    this.timeout = const Duration(seconds: 8),
    this.maxConcurrent = 4,
    this.maxCacheEntries = 128,
    DateTime Function()? clock,
    Duration Function()? monotonicClock,
  })  : _lookup = lookup,
        _routingGeneration = routingGeneration,
        _clock = clock ?? DateTime.now,
        _monotonicClock = monotonicClock ?? _newMonotonicClock() {
    if (maxConcurrent < 1 ||
        maxCacheEntries < 1 ||
        timeout <= Duration.zero ||
        successTtl <= Duration.zero ||
        failureTtl <= Duration.zero) {
      throw ArgumentError('Invalid provider resolver limits.');
    }
  }

  final ZapProviderLookup _lookup;
  final int Function() _routingGeneration;
  final DateTime Function() _clock;
  final Duration Function() _monotonicClock;
  final Duration successTtl;
  final Duration failureTtl;
  final Duration timeout;
  final int maxConcurrent;
  final int maxCacheEntries;
  final _cache = <String, _ProviderCacheEntry>{};
  final _inFlight = <String, Future<ZapProviderResolution?>>{};

  /// The profile itself is checked here; this does not authenticate the
  /// transport or prove that the profile is the newest available one.
  Future<String?> resolve({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    final resolution = await resolveWithValidity(
        profile: profile, recipientPubkey: recipientPubkey);
    return resolution != null && isCurrent(resolution) ? resolution.key : null;
  }

  /// Includes the original cache deadline; cache hits do not extend it. This
  /// snapshot can expire after any await: call [isCurrent] at the point of use.
  Future<ZapProviderResolution?> resolveWithValidity({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(recipientPubkey) ||
        profile.kind != 0 ||
        profile.pubkey != recipientPubkey ||
        !profile.verify()) {
      return null;
    }
    return _resolveVerified(profile: profile, recipientPubkey: recipientPubkey);
  }

  /// Verify a bounded profile in a worker before using the same cache and
  /// transport. Routing is checked on both sides of the worker. This method
  /// must be used only through a bounded caller; unbounded compute() calls can
  /// exhaust isolates. It does not establish which profile is newest.
  Future<ZapProviderResolution?> resolveWithValidityOffThread({
    required NostrEvent profile,
    required String recipientPubkey,
    required bool Function() isStillAllowed,
  }) async {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(recipientPubkey) ||
        profile.id.length != 64 ||
        profile.sig.length != 128 ||
        profile.pubkey != recipientPubkey ||
        profile.kind != 0 ||
        profile.content.length > 16384 ||
        profile.tags.length > 128) {
      return null;
    }
    var size = 0;
    final copiedTags = <List<String>>[];
    for (final tag in profile.tags) {
      if (tag.length > 16) return null;
      for (final value in tag) {
        if (value.length > 2048) return null;
        size += value.length;
        if (size > 32768) return null;
      }
      copiedTags.add(List<String>.of(tag));
    }
    final snapshot = NostrEvent(
      id: profile.id,
      pubkey: profile.pubkey,
      createdAt: profile.createdAt,
      kind: profile.kind,
      tags: copiedTags,
      content: profile.content,
      sig: profile.sig,
    );
    final generation = _routingGeneration();
    try {
      final verified = await compute(_verifyProfileOffThread, snapshot);
      if (verified == null ||
          generation != _routingGeneration() ||
          !isStillAllowed()) {
        return null;
      }
      return await _resolveVerified(
          profile: verified, recipientPubkey: recipientPubkey);
    } catch (_) {
      return null;
    }
  }

  Future<ZapProviderResolution?> _resolveVerified({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    if (profile.pubkey != recipientPubkey || profile.kind != 0) return null;
    final uri = zapProviderUriFromProfile(profile);
    if (uri == null) return null;

    final generation = _routingGeneration();
    final cacheId = '$generation:${profile.id}';
    final cached = _cache.remove(cacheId);
    if (cached != null && _entryIsCurrent(cached)) {
      _cache[cacheId] = cached;
      return cached.key == null
          ? null
          : ZapProviderResolution._(
              cached.key!, profile.id, generation, cached);
    }
    final pending = _inFlight[cacheId];
    if (pending != null) return pending;
    if (_inFlight.length >= maxConcurrent) return null;

    final result = Completer<ZapProviderResolution?>();
    _inFlight[cacheId] = result.future;
    ZapProviderLookupOperation operation;
    try {
      operation = _lookup.start(uri);
    } catch (_) {
      _remember(cacheId, null);
      _inFlight.remove(cacheId);
      result.complete(null);
      return result.future;
    }
    void finish(String? key) {
      if (!result.isCompleted) {
        final stillCurrent = generation == _routingGeneration();
        final entry = stillCurrent ? _remember(cacheId, key) : null;
        result.complete(entry == null || key == null
            ? null
            : ZapProviderResolution._(key, profile.id, generation, entry));
      }
    }

    final timer = Timer(timeout, () {
      finish(null);
      try {
        operation.cancel();
      } catch (_) {
        // Fail closed; keep the slot occupied until the operation settles.
      }
    });
    try {
      operation.result.then((response) {
        finish(_parseKey(response));
      }, onError: (Object _, StackTrace __) {
        finish(null);
      }).whenComplete(() {
        timer.cancel();
        _inFlight.remove(cacheId);
      });
    } catch (_) {
      timer.cancel();
      finish(null);
      try {
        operation.cancel();
      } catch (_) {}
      // We cannot prove the operation stopped, so keep its slot occupied.
    }
    return result.future;
  }

  /// Recheck immediately before using a resolution. Eviction, clock rollback,
  /// monotonic or wall-clock expiry, and routing changes all fail closed. Callers
  /// must separately check profile freshness and their own result lifetime.
  bool isCurrent(ZapProviderResolution resolution) {
    final id = '${resolution.routingGeneration}:${resolution.profileId}';
    return resolution.routingGeneration == _routingGeneration() &&
        identical(_cache[id], resolution._entry) &&
        _entryIsCurrent(resolution._entry);
  }

  bool _entryIsCurrent(_ProviderCacheEntry entry) {
    final now = _clock();
    final tick = _monotonicClock();
    return !now.isBefore(entry.observedAt) &&
        now.isBefore(entry.expiresAt) &&
        tick >= entry.observedTick &&
        tick < entry.expiresTick;
  }

  _ProviderCacheEntry _remember(String id, String? key) {
    _cache.remove(id);
    final now = _clock();
    final tick = _monotonicClock();
    final ttl = key == null ? failureTtl : successTtl;
    final entry = _ProviderCacheEntry(key, now, now.add(ttl), tick, tick + ttl);
    _cache[id] = entry;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return entry;
  }
}

/// Derives the lookup URI only. The caller must independently verify the
/// profile signature and its association with the recipient before using it.
Uri? zapProviderUriFromProfile(NostrEvent profile) {
  if (profile.content.length > 16384) return null;
  final data = safeJsonDecode(profile.content, maxLength: 16384);
  if (data is! Map<String, dynamic> || data['lud16'] is! String) return null;
  final address = (data['lud16'] as String).trim();
  if (address.length > 320) return null;
  final parts = address.split('@');
  if (parts.length != 2) return null;
  final name = parts[0];
  final domain = parts[1].toLowerCase();
  if (!RegExp(r'^[A-Za-z0-9_+.-]{1,64}$').hasMatch(name) ||
      name == '.' ||
      name == '..' ||
      domain.length > 253 ||
      !RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
          .hasMatch(domain)) {
    return null;
  }
  final url = Uri.https(domain, '/.well-known/lnurlp/$name');
  return isSafeZapProviderUri(url) ? url : null;
}

/// Only a conservative Lightning-address URL shape; DNS/IP safety must still
/// be enforced by the transport at connect time.
bool isSafeZapProviderUri(Uri url) {
  final domain = url.host.toLowerCase();
  if (url.scheme != 'https' ||
      url.userInfo.isNotEmpty ||
      url.hasQuery ||
      url.hasFragment ||
      (url.hasPort && url.port != 443) ||
      domain.length > 253 ||
      !RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
          .hasMatch(domain)) {
    return false;
  }
  final segments = url.pathSegments;
  if (segments.length != 3 ||
      segments[0] != '.well-known' ||
      segments[1] != 'lnurlp' ||
      segments[2] == '.' ||
      segments[2] == '..' ||
      !RegExp(r'^[A-Za-z0-9_+.-]{1,64}$').hasMatch(segments[2])) {
    return false;
  }
  const blockedSuffixes = [
    '.local',
    '.localhost',
    '.internal',
    '.onion',
    '.test',
    '.invalid',
    '.example',
    '.home.arpa'
  ];
  return domain != 'home.arpa' && !blockedSuffixes.any(domain.endsWith);
}

String? _parseKey(ZapProviderLookupResponse response) {
  if (response.statusCode != 200 || response.body.length > 16384) return null;
  final data = safeJsonDecode(response.body, maxLength: 16384);
  if (data is! Map<String, dynamic> || data['allowsNostr'] != true) return null;
  final value = data['nostrPubkey'];
  if (value is! String || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value)) {
    return null;
  }
  return value.toLowerCase();
}

NostrEvent? _verifyProfileOffThread(NostrEvent event) =>
    NostrEvent.fromJsonVerified(event.toJson());
