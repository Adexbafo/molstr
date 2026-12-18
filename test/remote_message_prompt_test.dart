// ignore_for_file: experimental_member_use
import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/private_messages.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/features/messages/message_service.dart';
import 'package:molstr/features/messages/messages_page.dart';

class _Bunker extends IdentityService {
  final key = '2b' * 32;
  late final pub = bip340.getPublicKey(key);
  int calls = 0;
  bool reject = false;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: pub, npub: '', type: IdentityType.bunker);
  @override
  Future<String?> currentNsecHex() async => null;
  @override
  Future<String?> decryptNip44(
      {required String ciphertext, required String senderPubkey}) async {
    calls++;
    if (reject) throw StateError('Rejected');
    return nip44.Nip44.decryptMessage(ciphertext, key, senderPubkey);
  }
}

class _Relay extends RelayService {
  int calls = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    calls++;
    return const RelayQueryResult(events: [], respondingRelays: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final senderKey = '1a' * 32;
  final sender = bip340.getPublicKey(senderKey);
  Future<NostrEvent> wrap(String text, _Bunker signer) async =>
      (await wrapPrivateMessage(
              senderPrivateKeyHex: senderKey,
              senderPubkey: sender,
              recipients: [signer.pub],
              content: text,
              nowSeconds: 1700000000))
          .firstWhere((wrap) =>
              wrap.tags.any((tag) => tag.first == 'p' && tag[1] == signer.pub));

  test(
      'remote signer never decrypts in background; explicit loads are bounded and cached',
      () async {
    final signer = _Bunker();
    final service =
        MessageService(identityService: signer, relayService: _Relay());
    final wraps = [await wrap('first', signer), await wrap('second', signer)];
    expect(await service.decryptMessages(wraps), isEmpty);
    expect(signer.calls, 0);
    expect(service.amberLoadNotice, contains('Remote signer'));
    expect(await service.decryptMessages(wraps, allowAmberPrompt: true),
        hasLength(1));
    expect(signer.calls, 2);
    expect(await service.decryptMessages(wraps), hasLength(1));
    expect(signer.calls, 2);
    expect(await service.decryptMessages(wraps, allowAmberPrompt: true),
        hasLength(2));
    expect(signer.calls, 4);
    expect(await service.decryptMessages(wraps, allowAmberPrompt: true),
        hasLength(2));
    expect(signer.calls, 4);
  });

  test(
      'remote signer rejection stops immediately without requesting another wrap',
      () async {
    final signer = _Bunker()..reject = true;
    final service =
        MessageService(identityService: signer, relayService: _Relay());
    final wraps = [await wrap('first', signer), await wrap('second', signer)];
    expect(
        await service.decryptMessages(wraps, allowAmberPrompt: true), isEmpty);
    expect(signer.calls, 1);
    expect(service.amberLoadNotice, contains('Nothing else was requested'));
  });

  testWidgets('remote signer inbox waits for explicit Load messages',
      (tester) async {
    final signer = _Bunker();
    final relay = _Relay();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MessagesPage(
                identityService: signer,
                relayService: relay,
                relays: const [],
                pubkey: signer.pub,
                identityType: IdentityType.bunker,
                loadImages: false))));
    await tester.pumpAndSettle();
    expect(relay.calls, 0);
    expect(signer.calls, 0);
    expect(find.text('Load messages'), findsOneWidget);
  });
}
