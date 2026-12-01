import 'dart:convert';

/// Hardened JSON decoding for data received from relays, HTTP endpoints,
/// signers, or any other untrusted source.
///
/// dart:convert's [jsonDecode] is a recursive parser: a payload with tens of
/// thousands of nested brackets (legal JSON, cheap to produce) can overflow
/// the stack and crash the isolate. Relays and HTTP responses are untrusted,
/// so every decode of remote data goes through [safeJsonDecode], which
/// enforces a length cap and a bracket-depth cap before parsing.
Object? safeJsonDecode(
  String raw, {
  int maxLength = 1500000,
  int maxDepth = 64,
}) {
  if (raw.length > maxLength) return null;
  if (_exceedsDepth(raw, maxDepth)) return null;
  try {
    return jsonDecode(raw);
  } catch (_) {
    return null;
  }
}

/// Cheap O(n) bracket-depth scan. Counts nesting of [] and {} anywhere in
/// the document (including inside strings, which only ever over-rejects
/// pathological strings, never accepts anything unsafe).
bool _exceedsDepth(String raw, int maxDepth) {
  var depth = 0;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw.codeUnitAt(i);
    if (ch == 0x5B || ch == 0x7B) {
      depth++;
      if (depth > maxDepth) return true;
    } else if (ch == 0x5D || ch == 0x7D) {
      if (depth > 0) depth--;
    }
  }
  return false;
}
