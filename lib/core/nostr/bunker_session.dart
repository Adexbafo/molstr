import 'dart:async';
import 'dart:convert';

import 'package:ndk/ndk.dart';

import '../network/tor_proxy_service.dart';
import 'nostr_event.dart';
import 'relay_url_policy.dart';
import 'safe_json.dart';

abstract interface class BunkerSession {
  String get pubkey;
  String get sessionState;

  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    required List<List<String>> tags,
    required int createdAt,
  });

  Future<String?> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
  });

  Future<String?> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  });

  Future<void> dispose();
}

typedef BunkerSessionFactory = Future<BunkerSession>
    Function(String connectionString, [String? sessionState]);

class NdkBunkerSession implements BunkerSession {
  NdkBunkerSession._(this._ndk, this.pubkey, this._connection);

  final Ndk _ndk;
  final BunkerConnection _connection;

  @override
  final String pubkey;

  @override
  String get sessionState => jsonEncode(_connection.toJson());

  static Future<NdkBunkerSession> connect(
    String connectionString, [
    String? sessionState,
  ]) async {
    validateBunkerConnectionString(connectionString);
    final uri = Uri.parse(connectionString.trim());
    final allowOnion = TorProxyService.isTorRoutingActive;
    for (final relay in uri.queryParametersAll['relay'] ?? const <String>[]) {
      if (tryNormalizeRemoteRelayUrl(relay, allowOnion: allowOnion) == null) {
        throw const FormatException(
          'Onion bunker relays require Tor proxy to be enabled.',
        );
      }
    }

    final ndk = Ndk.emptyBootstrapRelaysConfig();
    try {
      final BunkerConnection? connection;
      if (sessionState == null) {
        connection = await ndk.accounts
            .loginWithBunkerUrl(
              bunkerUrl: connectionString,
              bunkers: ndk.bunkers,
              clientMetadata: const Nip46ClientMetadata(
                name: 'MolStr',
                perms: [
                  'get_public_key',
                  'sign_event',
                  'nip44_encrypt',
                  'nip44_decrypt',
                ],
              ),
            )
            .timeout(const Duration(seconds: 90));
      } else {
        final decoded = safeJsonDecode(sessionState);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Invalid stored bunker session.');
        }
        final rawConnection = BunkerConnection.fromJson(decoded);
        if (rawConnection.remotePubkey.toLowerCase() !=
                uri.host.toLowerCase() ||
            rawConnection.relays.isEmpty) {
          throw const FormatException('Invalid stored bunker session.');
        }
        final sanitizedRelays = <String>[];
        for (final relay in rawConnection.relays) {
          final clean = tryNormalizeRemoteRelayUrl(
            relay,
            allowOnion: allowOnion,
          );
          if (clean == null) {
            throw const FormatException('Invalid stored bunker session.');
          }
          if (!sanitizedRelays.contains(clean)) {
            sanitizedRelays.add(clean);
          }
        }
        connection = BunkerConnection(
          privateKey: rawConnection.privateKey,
          remotePubkey: rawConnection.remotePubkey,
          relays: sanitizedRelays,
        );
        await ndk.accounts
            .loginWithBunkerConnection(
              connection: connection,
              bunkers: ndk.bunkers,
            )
            .timeout(const Duration(seconds: 90));
      }
      final pubkey = ndk.accounts.getPublicKey();
      if (connection == null || pubkey == null) {
        throw StateError('The remote signer did not complete the connection.');
      }
      return NdkBunkerSession._(ndk, pubkey, connection);
    } catch (_) {
      await ndk.destroy();
      rethrow;
    }
  }

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    required List<List<String>> tags,
    required int createdAt,
  }) async {
    final signed = await _ndk.accounts.sign(
      Nip01Event(
        pubKey: pubkey,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: createdAt,
      ),
    );
    final signature = signed.sig;
    if (signature == null) {
      throw StateError('The remote signer returned an unsigned event.');
    }
    final event = NostrEvent(
      id: signed.id,
      pubkey: signed.pubKey,
      createdAt: signed.createdAt,
      kind: signed.kind,
      tags: signed.tags,
      content: signed.content,
      sig: signature,
    );
    if (!event.verify()) {
      throw StateError('The remote signer returned an invalid event.');
    }
    return event;
  }

  @override
  Future<String?> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
  }) async {
    final signer = _signer;
    return signer.encryptNip44(
      plaintext: plaintext,
      recipientPubKey: recipientPubkey,
    );
  }

  @override
  Future<String?> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) async {
    final signer = _signer;
    return signer.decryptNip44(
      ciphertext: ciphertext,
      senderPubKey: senderPubkey,
    );
  }

  EventSigner get _signer {
    final account = _ndk.accounts.getLoggedAccount();
    if (account == null || account.pubkey != pubkey) {
      throw StateError('The remote signer session is no longer active.');
    }
    return account.signer;
  }

  @override
  Future<void> dispose() => _ndk.destroy();
}

void validateBunkerConnectionString(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.scheme != 'bunker' ||
      !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(uri.host) ||
      uri.userInfo.isNotEmpty ||
      uri.fragment.isNotEmpty ||
      uri.queryParametersAll['secret']?.length != 1 ||
      uri.queryParameters['secret']?.isEmpty != false) {
    throw const FormatException('Enter a valid NIP-46 bunker connection URL.');
  }

  final relays = uri.queryParametersAll['relay'];
  if (relays == null ||
      relays.isEmpty ||
      relays.any(
        (relay) => tryNormalizeRemoteRelayUrl(relay, allowOnion: true) == null,
      )) {
    throw const FormatException(
      'The bunker URL must include at least one valid wss:// relay.',
    );
  }
}
