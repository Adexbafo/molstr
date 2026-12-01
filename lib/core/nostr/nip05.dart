import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'safe_json.dart';

class Nip05Verifier {
  Nip05Verifier._();
  static final Nip05Verifier instance = Nip05Verifier._();

  static const cachePrefix = 'nip05v3.';

  final _inFlight = <String, Future<bool>>{};

  Future<bool> verify(String identifier, String pubkeyHex) {
    final key = '${identifier.trim().toLowerCase()}|${pubkeyHex.toLowerCase()}';
    return _inFlight.putIfAbsent(
      key,
      () => _verify(key, identifier.trim(), pubkeyHex.toLowerCase()),
    );
  }

  Future<bool> _verify(String key, String identifier, String pubkeyHex) async {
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

    var ok = false;
    final at = identifier.lastIndexOf('@');

    if (at > 0 && at < identifier.length - 1) {
      final name = identifier.substring(0, at).toLowerCase();
      final domain = identifier.substring(at + 1).toLowerCase();
      try {
        final uri =
            Uri.https(domain, '/.well-known/nostr.json', {'name': name});
        final res = await http.get(uri).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) {
          final body = safeJsonDecode(res.body);
          final names = body is Map ? body['names'] : null;
          if (names is Map) {
            for (final entry in names.entries) {
              final entryName = entry.key;
              final value = entry.value;
              if (entryName is String &&
                  entryName.toLowerCase() == name &&
                  value is String) {
                ok = value.toLowerCase() == pubkeyHex;
                break;
              }
            }
          }
        }
      } catch (_) {}
    }

    await prefs.setString(
      '$cachePrefix$key',
      jsonEncode({'ok': ok, 'ts': DateTime.now().millisecondsSinceEpoch}),
    );
    return ok;
  }
}
