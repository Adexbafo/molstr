import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'http_url_policy.dart';
import 'identity_service.dart';
import 'safe_json.dart';

class BlossomUpload {
  static const int maxResponseBytes = 65536;

  static Future<String> upload({
    required List<int> bytes,
    required String filename,
    required String mimeType,
    required String server,
    required IdentityService identityService,
    Duration timeout = const Duration(seconds: 45),
    @visibleForTesting HttpClient Function()? clientFactory,
  }) async {
    // Validate the server URL BEFORE signing kind-24242 auth so external
    // signers (Amber / NIP-46 bunker) are never prompted for invalid,
    // cleartext, private-IP, internal-TLD, or clearnet-.onion servers.
    final torService = TorProxyService.activeInstalledService;
    final initialGen = torService?.routingGeneration;
    final allowOnion = TorProxyService.isTorRoutingActive;
    final normalizedServer = normalizeConfiguredHttpsServerUrl(
      server,
      allowOnion: allowOnion,
      allowLoopbackHttp: true,
    );
    final base = normalizedServer.endsWith('/')
        ? normalizedServer
        : '$normalizedServer/';
    final endpoint = Uri.parse(base).resolve('upload');

    final sha = sha256.convert(bytes).toString();
    final expiration =
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000;

    final authEvent = await identityService.signEvent(
      kind: 24242,
      content: 'MolStr upload',
      tags: [
        ['t', 'upload'],
        ['x', sha],
        ['expiration', '$expiration'],
      ],
    );

    if (torService != null && torService.routingGeneration != initialGen) {
      throw const SocketException(
        'Network routing changed while signing upload authorization.',
      );
    }

    final auth = base64Encode(utf8.encode(jsonEncode(authEvent.toJson())));

    final res = await fetchBoundedHttpBytes(
      endpoint,
      method: 'PUT',
      headers: {
        'Authorization': 'Nostr $auth',
        'Content-Type': mimeType,
      },
      body: bytes,
      maxBytes: maxResponseBytes,
      timeout: timeout,
      allowLoopbackHttp: true,
      clientFactory: clientFactory,
    );

    if (res.statusCode != 200 && res.statusCode != 201) {
      if (res.statusCode >= 300 && res.statusCode < 400) {
        throw const FormatException(
          'Blossom server attempted an unsupported HTTP redirect.',
        );
      }
      final bodyText = res.bodyUtf8;
      final preview =
          bodyText.length > 220 ? bodyText.substring(0, 220) : bodyText;
      throw Exception('Server returned ${res.statusCode}: $preview');
    }

    final data = safeJsonDecode(res.bodyUtf8, maxLength: maxResponseBytes);
    if (data is! Map) {
      throw const FormatException('Invalid Blossom upload response.');
    }

    final returnedSha = data['sha256'];
    if (returnedSha != null) {
      if (returnedSha is! String ||
          returnedSha.trim().toLowerCase() != sha.toLowerCase()) {
        throw const FormatException(
          'Blossom server returned a mismatched SHA-256 hash.',
        );
      }
    }

    final url = data['url'];
    if (url is String) {
      final safeMediaUrl = tryNormalizeRemoteHttpsUrl(
        url,
        allowOnion: TorProxyService.isTorRoutingActive,
      );
      if (safeMediaUrl != null) {
        return safeMediaUrl;
      }
    }

    throw Exception('Server did not return a secure public media URL.');
  }
}
