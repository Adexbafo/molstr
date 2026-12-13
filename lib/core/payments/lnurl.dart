import 'dart:async';
import 'dart:convert';

import '../nostr/safe_json.dart';
import 'zap_provider_resolver.dart';

final _lnurlHex64 = RegExp(r'^[0-9a-fA-F]{64}$');
final _lnurlName = RegExp(r'^[A-Za-z0-9_+.-]{1,64}$');
final _lnurlDomain =
    RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$');
const int _maxSendableMsats = 2100000000000000000;

/// Single-use cooperative cancellation handle for external-wallet LNURL
/// discovery and invoice callback requests.
///
/// Cancelling aborts any active [ZapProviderLookupOperation] immediately so
/// stalled DNS, SOCKS5, or TLS sockets do not outlive a timeout or dismissed UI.
class ZapExternalRequestControl {
  final List<void Function()> _cancelCallbacks = [];
  final Completer<void> _cancelledCompleter = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void onCancel(void Function() callback) {
    if (_cancelled) {
      try {
        callback();
      } catch (_) {}
      return;
    }
    _cancelCallbacks.add(callback);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_cancelCallbacks);
    _cancelCallbacks.clear();
    for (final callback in callbacks) {
      try {
        callback();
      } catch (_) {}
    }
    if (!_cancelledCompleter.isCompleted) {
      _cancelledCompleter.complete();
    }
  }

  Future<T?> wait<T>(Future<T> future) async {
    if (_cancelled) return null;
    final winner = await Future.any<Object?>([
      future.then<Object?>((value) => _CompletedValue<T>(value)),
      _cancelledCompleter.future.then<Object?>((_) => null),
    ]);
    if (_cancelled || winner is! _CompletedValue<T>) {
      return null;
    }
    return winner.value;
  }
}

class _CompletedValue<T> {
  const _CompletedValue(this.value);
  final T value;
}

class LightningAddress {
  const LightningAddress({required this.name, required this.domain});

  final String name;
  final String domain;

  static LightningAddress parse(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 320 ||
        trimmed.codeUnits.any((u) => u <= 0x20 || u == 0x7f)) {
      throw const FormatException(
        'Enter a Lightning address like name@domain.',
      );
    }
    final parts = trimmed.split('@');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      throw const FormatException(
        'Enter a Lightning address like name@domain.',
      );
    }
    final name = parts[0];
    final domain = parts[1].toLowerCase();
    if (!_lnurlName.hasMatch(name) ||
        name == '.' ||
        name == '..' ||
        domain.length > 253 ||
        !_lnurlDomain.hasMatch(domain)) {
      throw const FormatException('Enter a valid Lightning address.');
    }
    final candidate = Uri.https(domain, '/.well-known/lnurlp/$name');
    if (!isSafeZapProviderUri(candidate)) {
      throw const FormatException('Enter a valid public Lightning address.');
    }
    return LightningAddress(name: name, domain: domain);
  }

  Uri get lnurlpUrl => Uri.https(domain, '/.well-known/lnurlp/$name');

  @override
  String toString() => '$name@$domain';
}

class LnurlPayParams {
  const LnurlPayParams({
    required this.callback,
    required this.minSendable,
    required this.maxSendable,
    required this.metadata,
    required this.allowsNostr,
    this.nostrPubkey,
    this.commentAllowed = 0,
  });

  final String callback;
  final int minSendable;
  final int maxSendable;
  final String metadata;
  final bool allowsNostr;
  final String? nostrPubkey;
  final int commentAllowed;

  factory LnurlPayParams.fromJson(Map<String, dynamic> json) {
    if (json.containsKey('status')) {
      final status = json['status'];
      if (status is! String || status.trim().toUpperCase() == 'ERROR') {
        throw const FormatException('Lightning provider returned an error.');
      }
      if (status.trim().toUpperCase() != 'OK') {
        throw const FormatException('Invalid LNURL response status.');
      }
    }
    final callback = json['callback'];
    final minRaw = json['minSendable'];
    final maxRaw = json['maxSendable'];
    final metadata = json['metadata'];
    if (callback is! String || callback.isEmpty) {
      throw const FormatException(
        'Invalid LNURL response (missing callback).',
      );
    }
    if (minRaw is! int || maxRaw is! int) {
      throw const FormatException('Invalid LNURL response (missing limits).');
    }
    if (metadata is! String || metadata.length > 16384) {
      throw const FormatException('Invalid LNURL response (missing metadata).');
    }
    final callbackUri = Uri.tryParse(callback);
    if (callbackUri == null || !callbackUri.hasAuthority) {
      throw const FormatException('Invalid LNURL callback URL.');
    }
    if (callbackUri.scheme.toLowerCase() != 'https') {
      throw const FormatException('LNURL callback must use https.');
    }
    if (!isSafeZapInvoiceCallbackUri(callbackUri)) {
      throw const FormatException('Unsafe LNURL callback URL.');
    }
    if (minRaw <= 0 ||
        maxRaw <= 0 ||
        minRaw > maxRaw ||
        maxRaw > _maxSendableMsats) {
      throw const FormatException('Invalid LNURL amount limits.');
    }
    final allowsNostr = json['allowsNostr'] == true;
    final nostrRaw = json['nostrPubkey'];
    String? nostrPubkey;
    if (allowsNostr) {
      if (nostrRaw is! String || !_lnurlHex64.hasMatch(nostrRaw)) {
        throw const FormatException(
          'Invalid LNURL response (missing provider Nostr key).',
        );
      }
      nostrPubkey = nostrRaw.toLowerCase();
    } else if (nostrRaw != null) {
      if (nostrRaw is! String ||
          (nostrRaw.isNotEmpty && !_lnurlHex64.hasMatch(nostrRaw))) {
        throw const FormatException(
          'Invalid LNURL response (malformed provider Nostr key).',
        );
      }
      nostrPubkey = nostrRaw.isEmpty ? null : nostrRaw.toLowerCase();
    }
    final commentAllowedRaw = json['commentAllowed'];
    final commentAllowed = commentAllowedRaw is int && commentAllowedRaw > 0
        ? (commentAllowedRaw > 560 ? 560 : commentAllowedRaw)
        : 0;
    return LnurlPayParams(
      callback: callback,
      minSendable: minRaw,
      maxSendable: maxRaw,
      metadata: metadata,
      allowsNostr: allowsNostr,
      nostrPubkey: nostrPubkey,
      commentAllowed: commentAllowed,
    );
  }
}

/// Resolves LNURL-pay parameters over the pinned [lookup] transport.
///
/// Enforces conservative provider URL validation, public IPv4 pinning, TLS,
/// no redirects, bounded uncompressed responses, active Tor routing without
/// direct fallback, and socket teardown on timeout or [control] cancellation.
/// Never logs addresses, URLs, or response bodies.
Future<LnurlPayParams> fetchLnurlPayParams(
  LightningAddress address, {
  required ZapProviderLookup lookup,
  Duration timeout = const Duration(seconds: 20),
  ZapExternalRequestControl? control,
}) async {
  if (timeout <= Duration.zero) {
    throw const FormatException('Invalid LNURL lookup timeout.');
  }
  final url = address.lnurlpUrl;
  if (!isSafeZapProviderUri(url)) {
    throw const FormatException('Enter a valid public Lightning address.');
  }
  final activeControl = control ?? ZapExternalRequestControl();
  if (activeControl.isCancelled) {
    throw const FormatException('Zap request cancelled.');
  }

  var timedOut = false;
  final op = lookup.start(url);
  activeControl.onCancel(op.cancel);
  final timer = Timer(timeout, () {
    timedOut = true;
    try {
      op.cancel();
    } catch (_) {}
  });

  ZapProviderLookupResponse? res;
  try {
    res = await activeControl.wait(op.result);
  } on FormatException {
    rethrow;
  } catch (_) {
    if (timedOut) {
      throw const FormatException('Lightning address lookup timed out.');
    }
    if (activeControl.isCancelled) {
      throw const FormatException('Zap request cancelled.');
    }
    throw const FormatException('Could not securely reach Lightning provider.');
  } finally {
    timer.cancel();
  }

  if (res == null) {
    if (timedOut) {
      throw const FormatException('Lightning address lookup timed out.');
    }
    throw const FormatException('Zap request cancelled.');
  }
  if (res.statusCode != 200) {
    throw FormatException(
      'Lightning address lookup failed (${res.statusCode}).',
    );
  }
  if (res.body.isEmpty ||
      res.body.length > 16384 ||
      utf8.encode(res.body).length > 16384) {
    throw const FormatException('Invalid LNURL response.');
  }

  try {
    final data = safeJsonDecode(res.body, maxLength: 16384);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Invalid LNURL response.');
    }
    return LnurlPayParams.fromJson(data);
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('Invalid LNURL response.');
  }
}

int satsToMsats(int sats) {
  // Bound before multiplication to prevent native-int overflow or wrapping.
  if (sats <= 0 || sats > 2100000000000000) {
    throw const FormatException('Invalid zap amount.');
  }
  return sats * 1000;
}

void validateAmountMsats(int amountMsats, LnurlPayParams params) {
  if (amountMsats <= 0 || amountMsats > _maxSendableMsats) {
    throw const FormatException('Invalid zap amount.');
  }
  if (amountMsats < params.minSendable) {
    final minSats = (params.minSendable / 1000).ceil();
    throw FormatException('Amount below minimum ($minSats sats).');
  }
  if (amountMsats > params.maxSendable) {
    final maxSats = (params.maxSendable / 1000).floor();
    throw FormatException('Amount above maximum ($maxSats sats).');
  }
}
