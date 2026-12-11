import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../nostr/nostr_event.dart';
import '../nostr/safe_json.dart';

const int _maxZapMsats = 2100000000000000000;
final RegExp _hex64Lower = RegExp(r'^[0-9a-f]{64}$');
final RegExp _hex64Any = RegExp(r'^[0-9a-fA-F]{64}$');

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
  const ZapProviderLookupResponse({
    required this.statusCode,
    required this.body,
  });

  final int statusCode;
  final String body;
}

Duration Function() _newMonotonicClock() {
  final stopwatch = Stopwatch()..start();
  return () => stopwatch.elapsed;
}

class _OutgoingDiscoveryData {
  const _OutgoingDiscoveryData({
    required this.providerUri,
    required this.callbackUri,
    required this.minSendableMsats,
    required this.maxSendableMsats,
  });

  final Uri providerUri;
  final Uri callbackUri;
  final int minSendableMsats;
  final int maxSendableMsats;
}

class _ProviderCacheEntry {
  const _ProviderCacheEntry(
    this.key,
    this.outgoing,
    this.observedAt,
    this.expiresAt,
    this.observedTick,
    this.expiresTick,
  );

  final String? key;
  final _OutgoingDiscoveryData? outgoing;
  final DateTime observedAt;
  final DateTime expiresAt;
  final Duration observedTick;
  final Duration expiresTick;
}

/// A cached provider assertion with its original, non-sliding expiry.
/// This is not evidence of a globally current profile or independent payment.
class ZapProviderResolution {
  const ZapProviderResolution._(
    this.key,
    this.profileId,
    this.routingGeneration,
    this._entry,
  );

  final String key;
  final String profileId;
  final int routingGeneration;
  final _ProviderCacheEntry _entry;

  DateTime get observedAt => _entry.observedAt;
  DateTime get expiresAt => _entry.expiresAt;
}

/// Profile- and route-bound outgoing LNURL-pay discovery metadata with its
/// original non-sliding expiry. Vetted cross-host HTTPS callbacks are allowed,
/// subject to transport-level public IPv4 pinning, TLS verification, no
/// redirects, and active Tor routing. Never treat this as payee authentication
/// or payment authorization; recheck [ZapProviderResolver.isOutgoingCurrent].
class ZapOutgoingProviderResolution {
  const ZapOutgoingProviderResolution._({
    required this.providerPubkey,
    required this.recipientPubkey,
    required this.profileId,
    required this.providerUri,
    required this.callbackUri,
    required this.minSendableMsats,
    required this.maxSendableMsats,
    required this.routingGeneration,
    required _ProviderCacheEntry entry,
  }) : _entry = entry;

  final String providerPubkey;
  final String recipientPubkey;
  final String profileId;
  final Uri providerUri;
  final Uri callbackUri;
  final int minSendableMsats;
  final int maxSendableMsats;
  final int routingGeneration;
  final _ProviderCacheEntry _entry;

  DateTime get observedAt => _entry.observedAt;
  DateTime get expiresAt => _entry.expiresAt;

  bool allowsAmountMsats(int amountMsats) =>
      amountMsats > 0 &&
      amountMsats >= minSendableMsats &&
      amountMsats <= maxSendableMsats;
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
  final _inFlight = <String, Future<(_ProviderCacheEntry?, int)>>{};

  /// The profile itself is checked here; this does not authenticate the
  /// transport or prove that the profile is the newest available one.
  Future<String?> resolve({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    final resolution = await resolveWithValidity(
      profile: profile,
      recipientPubkey: recipientPubkey,
    );
    return resolution != null && isCurrent(resolution) ? resolution.key : null;
  }

  /// Includes the original cache deadline; cache hits do not extend it. This
  /// snapshot can expire after any await: call [isCurrent] at the point of use.
  Future<ZapProviderResolution?> resolveWithValidity({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    final snapshot = _boundedSnapshot(profile, recipientPubkey);
    if (snapshot == null) return null;
    final verified = NostrEvent.fromJsonVerified(snapshot.toJson());
    if (verified == null) return null;
    final (entry, generation) = await _resolveEntryVerified(
      profile: verified,
      recipientPubkey: recipientPubkey,
    );
    if (entry == null || entry.key == null) return null;
    return ZapProviderResolution._(entry.key!, verified.id, generation, entry);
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
    final snapshot = _boundedSnapshot(profile, recipientPubkey);
    if (snapshot == null) return null;
    final generation = _routingGeneration();
    try {
      final verified = await compute(_verifyProfileOffThread, snapshot);
      if (verified == null ||
          generation != _routingGeneration() ||
          !isStillAllowed()) {
        return null;
      }
      final (entry, resolvedGeneration) = await _resolveEntryVerified(
        profile: verified,
        recipientPubkey: recipientPubkey,
      );
      if (entry == null || entry.key == null) return null;
      return ZapProviderResolution._(
        entry.key!,
        verified.id,
        resolvedGeneration,
        entry,
      );
    } catch (_) {
      return null;
    }
  }

  /// Resolves outgoing LNURL-pay callback, amount limits, and provider key for
  /// a verified recipient profile. Fails closed if callback or limits are
  /// missing or unsafe. Recheck [isOutgoingCurrent] immediately before use.
  Future<ZapOutgoingProviderResolution?> resolveOutgoingWithValidity({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    final snapshot = _boundedSnapshot(profile, recipientPubkey);
    if (snapshot == null) return null;
    final verified = NostrEvent.fromJsonVerified(snapshot.toJson());
    if (verified == null) return null;
    final (entry, generation) = await _resolveEntryVerified(
      profile: verified,
      recipientPubkey: recipientPubkey,
    );
    return _toOutgoingResolution(
      entry: entry,
      recipientPubkey: recipientPubkey,
      profileId: verified.id,
      generation: generation,
    );
  }

  /// Worker-verified outgoing LNURL-pay discovery resolution. Must only be
  /// called by a concurrency-bounded owner.
  Future<ZapOutgoingProviderResolution?> resolveOutgoingWithValidityOffThread({
    required NostrEvent profile,
    required String recipientPubkey,
    required bool Function() isStillAllowed,
  }) async {
    final snapshot = _boundedSnapshot(profile, recipientPubkey);
    if (snapshot == null) return null;
    final generation = _routingGeneration();
    try {
      final verified = await compute(_verifyProfileOffThread, snapshot);
      if (verified == null ||
          generation != _routingGeneration() ||
          !isStillAllowed()) {
        return null;
      }
      final (entry, resolvedGeneration) = await _resolveEntryVerified(
        profile: verified,
        recipientPubkey: recipientPubkey,
      );
      return _toOutgoingResolution(
        entry: entry,
        recipientPubkey: recipientPubkey,
        profileId: verified.id,
        generation: resolvedGeneration,
      );
    } catch (_) {
      return null;
    }
  }

  ZapOutgoingProviderResolution? _toOutgoingResolution({
    required _ProviderCacheEntry? entry,
    required String recipientPubkey,
    required String profileId,
    required int generation,
  }) {
    final key = entry?.key;
    final outgoing = entry?.outgoing;
    if (entry == null || key == null || outgoing == null) {
      return null;
    }
    return ZapOutgoingProviderResolution._(
      providerPubkey: key,
      recipientPubkey: recipientPubkey,
      profileId: profileId,
      providerUri: outgoing.providerUri,
      callbackUri: outgoing.callbackUri,
      minSendableMsats: outgoing.minSendableMsats,
      maxSendableMsats: outgoing.maxSendableMsats,
      routingGeneration: generation,
      entry: entry,
    );
  }

  NostrEvent? _boundedSnapshot(NostrEvent profile, String recipientPubkey) {
    if (!_hex64Lower.hasMatch(recipientPubkey) ||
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
    return NostrEvent(
      id: profile.id,
      pubkey: profile.pubkey,
      createdAt: profile.createdAt,
      kind: profile.kind,
      tags: copiedTags,
      content: profile.content,
      sig: profile.sig,
    );
  }

  Future<(_ProviderCacheEntry?, int)> _resolveEntryVerified({
    required NostrEvent profile,
    required String recipientPubkey,
  }) async {
    final generation = _routingGeneration();
    if (profile.pubkey != recipientPubkey || profile.kind != 0) {
      return (null, generation);
    }
    final uri = zapProviderUriFromProfile(profile);
    if (uri == null) return (null, generation);

    final cacheId = '$generation:${profile.id}';
    final cached = _cache.remove(cacheId);
    if (cached != null && _entryIsCurrent(cached)) {
      _cache[cacheId] = cached;
      return (cached, generation);
    }
    final pending = _inFlight[cacheId];
    if (pending != null) return pending;
    if (_inFlight.length >= maxConcurrent) return (null, generation);

    final result = Completer<(_ProviderCacheEntry?, int)>();
    _inFlight[cacheId] = result.future;
    ZapProviderLookupOperation operation;
    try {
      operation = _lookup.start(uri);
    } catch (_) {
      _remember(cacheId, null, null);
      _inFlight.remove(cacheId);
      result.complete((null, generation));
      return result.future;
    }
    void finish((String?, _OutgoingDiscoveryData?) parsed) {
      if (!result.isCompleted) {
        final stillCurrent = generation == _routingGeneration();
        final (key, outgoing) = parsed;
        final entry = stillCurrent ? _remember(cacheId, key, outgoing) : null;
        result.complete((entry, generation));
      }
    }

    final timer = Timer(timeout, () {
      finish((null, null));
      try {
        operation.cancel();
      } catch (_) {
        // Fail closed; keep the slot occupied until the operation settles.
      }
    });
    try {
      operation.result.then((response) {
        finish(_parseDiscovery(response, uri));
      }, onError: (Object _, StackTrace __) {
        finish((null, null));
      }).whenComplete(() {
        timer.cancel();
        _inFlight.remove(cacheId);
      });
    } catch (_) {
      timer.cancel();
      finish((null, null));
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
        resolution._entry.key != null &&
        _entryIsCurrent(resolution._entry);
  }

  /// Recheck an outgoing discovery snapshot immediately before callback,
  /// reservation, and final NWC publication.
  bool isOutgoingCurrent(ZapOutgoingProviderResolution resolution) {
    final id = '${resolution.routingGeneration}:${resolution.profileId}';
    return resolution.routingGeneration == _routingGeneration() &&
        identical(_cache[id], resolution._entry) &&
        resolution._entry.key != null &&
        resolution._entry.outgoing != null &&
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

  _ProviderCacheEntry _remember(
    String id,
    String? key,
    _OutgoingDiscoveryData? outgoing,
  ) {
    _cache.remove(id);
    final now = _clock();
    final tick = _monotonicClock();
    final ttl = key == null ? failureTtl : successTtl;
    final entry = _ProviderCacheEntry(
      key,
      key == null ? null : outgoing,
      now,
      now.add(ttl),
      tick,
      tick + ttl,
    );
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
    '.home.arpa',
  ];
  return domain != 'home.arpa' && !blockedSuffixes.any(domain.endsWith);
}

/// Validates the structural shape of an outgoing LNURL-pay callback URL.
/// Permits vetted cross-host HTTPS domains; transport-level DNS/IP pinning,
/// TLS verification, redirect blocking, and Tor routing remain mandatory.
bool isSafeZapInvoiceCallbackUri(Uri callback) {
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
  if (callback.pathSegments.any(
        (segment) => segment == '.' || segment == '..' || hasControl(segment),
      ) ||
      hasControl(callback.host)) {
    return false;
  }
  final entries = callback.queryParametersAll;
  if (entries.length > 32) return false;
  for (final entry in entries.entries) {
    final lower = entry.key.toLowerCase();
    if (lower == 'amount' ||
        lower == 'nostr' ||
        entry.value.length > 8 ||
        hasControl(entry.key) ||
        entry.value.any(hasControl)) {
      return false;
    }
  }
  return true;
}

(String?, _OutgoingDiscoveryData?) _parseDiscovery(
  ZapProviderLookupResponse response,
  Uri providerUri,
) {
  if (response.statusCode != 200 ||
      response.body.length > 16384 ||
      utf8.encode(response.body).length > 16384) {
    return (null, null);
  }
  final data = safeJsonDecode(response.body, maxLength: 16384);
  if (data is! Map<String, dynamic> || data['allowsNostr'] != true) {
    return (null, null);
  }
  final pubkey = data['nostrPubkey'];
  if (pubkey is! String || !_hex64Any.hasMatch(pubkey)) {
    return (null, null);
  }
  final normalizedKey = pubkey.toLowerCase();
  final callbackRaw = data['callback'];
  final minRaw = data['minSendable'];
  final maxRaw = data['maxSendable'];
  final metadata = data['metadata'];
  if (callbackRaw is! String ||
      callbackRaw.isEmpty ||
      callbackRaw.length > 2048 ||
      callbackRaw != callbackRaw.trim() ||
      minRaw is! int ||
      maxRaw is! int ||
      minRaw <= 0 ||
      maxRaw < minRaw ||
      maxRaw > _maxZapMsats ||
      metadata is! String ||
      metadata.length > 16384) {
    return (normalizedKey, null);
  }
  final callbackUri = Uri.tryParse(callbackRaw);
  if (callbackUri == null || !isSafeZapInvoiceCallbackUri(callbackUri)) {
    return (normalizedKey, null);
  }
  return (
    normalizedKey,
    _OutgoingDiscoveryData(
      providerUri: providerUri,
      callbackUri: callbackUri,
      minSendableMsats: minRaw,
      maxSendableMsats: maxRaw,
    ),
  );
}

NostrEvent? _verifyProfileOffThread(NostrEvent event) =>
    NostrEvent.fromJsonVerified(event.toJson());
