import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'http_url_policy.dart';
import 'identity_service.dart';
import 'safe_json.dart';

enum BlossomUploadStage { authorization, transfer, response }

/// Contains only a numeric HTTP status, never an untrusted response body,
/// request authorization, filename, file content, or encryption material.
class BlossomUploadRejected implements Exception {
  const BlossomUploadRejected(this.statusCode);
  final int statusCode;
  String get safeMessage => switch (statusCode) {
        401 => 'The upload host rejected authorization (HTTP 401).',
        402 =>
          'The upload host requires payment (HTTP 402). No payment was attempted.',
        403 => 'The upload host denied this upload (HTTP 403).',
        409 => 'The upload host reported a file hash conflict (HTTP 409).',
        411 => 'The upload host requires a valid content length (HTTP 411).',
        413 => 'The upload host rejected the file size (HTTP 413).',
        415 =>
          'The upload host rejected the file type (HTTP 415). Encrypted files require binary-upload support.',
        429 => 'The upload host is rate-limiting uploads (HTTP 429).',
        _ => 'The upload host rejected the upload (HTTP $statusCode).',
      };
  @override
  String toString() => safeMessage;
}

class BlossomUpload {
  static const int maxResponseBytes = 65536;

  static Future<String> upload({
    required List<int> bytes,
    required String filename,
    required String mimeType,
    required String server,
    required IdentityService identityService,
    Duration timeout = const Duration(seconds: 45),
    String? expectedPubkey,
    void Function(BlossomUploadStage stage)? onStage,
    void Function(BoundedHttpPhase phase)? onTransportPhase,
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

    final identityGeneration = identityService.mutationGeneration;
    onStage?.call(BlossomUploadStage.authorization);
    final authEvent = await identityService.signEvent(
      kind: 24242,
      content: 'MolStr upload',
      tags: [
        ['t', 'upload'],
        ['x', sha],
        ['expiration', '$expiration'],
      ],
    );

    if (identityService.isMutatingCredentials ||
        identityService.mutationGeneration != identityGeneration ||
        (expectedPubkey != null &&
            authEvent.pubkey != expectedPubkey.toLowerCase())) {
      throw StateError('The account changed while authorizing the upload.');
    }

    if (torService != null && torService.routingGeneration != initialGen) {
      throw const SocketException(
        'Network routing changed while signing upload authorization.',
      );
    }

    final auth = base64Encode(utf8.encode(jsonEncode(authEvent.toJson())));

    onStage?.call(BlossomUploadStage.transfer);
    final res = await fetchBoundedHttpBytes(
      endpoint,
      method: 'PUT',
      headers: {
        'Authorization': 'Nostr $auth',
        'Content-Type': mimeType,
        // BUD-02 optional body hash supports early authorization/policy checks.
        // For a private attachment this is the ciphertext hash, never its key.
        'X-SHA-256': sha,
      },
      body: bytes,
      maxBytes: maxResponseBytes,
      timeout: timeout,
      allowLoopbackHttp: true,
      clientFactory: clientFactory,
      onPhase: onTransportPhase,
    );

    if (res.statusCode != 200 && res.statusCode != 201) {
      if (res.statusCode >= 300 && res.statusCode < 400) {
        throw const FormatException(
          'Blossom server attempted an unsupported HTTP redirect.',
        );
      }
      throw BlossomUploadRejected(res.statusCode);
    }

    onStage?.call(BlossomUploadStage.response);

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
