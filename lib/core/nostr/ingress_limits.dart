/// Size and rate caps for data ingested from relays (Group E3).
///
/// A malicious relay can send oversized frames, huge note bodies, or massive
/// tag arrays to burn memory and CPU (OOM / jank). Everything inbound passes
/// these pure, testable checks before it reaches parsing or UI.
class IngressLimits {
  IngressLimits._();

  /// Largest raw WebSocket frame we will consider parsing (1 MB).
  /// NIP-01 maximum event size is 128 KB; 1 MB leaves room for large
  /// subscriptions while still bounding memory.
  static const maxMessageLength = 1000000;

  /// Largest note/article/poll body accepted (96 KB), well above any
  /// legitimate post and far below memory-attack territory.
  static const maxEventContentLength = 96000;

  /// Most tags a single event may carry.
  static const maxTagCount = 512;

  /// Longest ordinary tag value accepted.
  static const maxTagValueLength = 2048;

  /// Narrow exceptions for kind-9735 receipt payloads. These match the later
  /// verification-stage limits and do not make a receipt trusted.
  static const maxZapDescriptionLength = 16384;
  static const maxZapInvoiceLength = 4096;

  /// Largest `limit` we send in a REQ filter (NIP-01 recommend 500).
  static const maxQueryLimit = 500;

  static bool acceptMessage(String raw) => raw.length <= maxMessageLength;

  /// True when an event JSON object is safe to keep and verify.
  /// Signature verification happens later on an isolate; this only bounds
  /// the memory the raw object can consume.
  static bool acceptEvent(Map<String, dynamic> event) {
    final content = event['content'];
    if (content is String && content.length > maxEventContentLength) {
      return false;
    }
    final tags = event['tags'];
    if (tags is! List) return true;
    if (tags.length > maxTagCount) return false;
    for (final tag in tags) {
      if (tag is! List) continue;
      for (var index = 0; index < tag.length; index++) {
        final item = tag[index];
        var limit = maxTagValueLength;
        if (event['kind'] == 9735 && index == 1 && tag.isNotEmpty) {
          if (tag[0] == 'description') limit = maxZapDescriptionLength;
          if (tag[0] == 'bolt11') limit = maxZapInvoiceLength;
        }
        if (item is String && item.length > limit) return false;
      }
    }
    return true;
  }

  /// Clamps a REQ `limit` into 1..[maxQueryLimit]. Non-numeric input falls
  /// back to [fallback].
  static int clampLimit(Object? raw, {int fallback = 100}) {
    final value = raw is int
        ? raw
        : raw is String
            ? int.tryParse(raw)
            : null;
    if (value == null) return fallback;
    if (value < 1) return 1;
    if (value > maxQueryLimit) return maxQueryLimit;
    return value;
  }
}
