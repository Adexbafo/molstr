// ignore_for_file: experimental_member_use
import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:molstr/features/messages/messages_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/private_messages.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/messages/message_service.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

class FakeAmber extends IdentityService {
  FakeAmber(this.key, this.pubkey);
  final String key;
  final String pubkey;
  bool remembered = false;
  bool rejected = false;
  bool switched = false;
  bool switchDuringDecrypt = false;
  int background = 0;
  int prompts = 0;
  @override
  Future<String?> currentNsecHex() async => null;
  @override
  Future<Identity?> currentIdentity() async => Identity(
      pubkey: switched ? List.filled(64, 'a').join() : pubkey,
      npub: '',
      type: IdentityType.amber);
  @override
  Future<String?> tryAmberDecryptNip44(
      {required String ciphertext,
      required String senderPubkey,
      required String expectedPubkey}) async {
    background++;
    if (rejected) throw StateError('rejected');
    if (!remembered) return null;
    if (switchDuringDecrypt) switched = true;
    return nip44.Nip44.decryptMessage(ciphertext, key, senderPubkey);
  }

  @override
  Future<String?> decryptAmberNip44ForAccount(
      {required String ciphertext,
      required String senderPubkey,
      required String expectedPubkey}) async {
    prompts++;
    return nip44.Nip44.decryptMessage(ciphertext, key, senderPubkey);
  }
}

class CountingRelay extends RelayService {
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    return const RelayQueryResult(events: [], respondingRelays: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final aliceKey = List.filled(32, '1a').join();
  final bobKey = List.filled(32, '2b').join();
  final alice = bip340.getPublicKey(aliceKey);
  final bob = bip340.getPublicKey(bobKey);
  Future<List<dynamic>> wraps() async => (await wrapPrivateMessage(
          senderPrivateKeyHex: aliceKey,
          senderPubkey: alice,
          recipients: [bob],
          content: 'hello',
          nowSeconds: 1700000000))
      .where(
          (e) => e.tags.any((t) => t.length > 1 && t[0] == 'p' && t[1] == bob))
      .toList();
  test('remembered permission opens and caches both layers without prompts',
      () async {
    final signer = FakeAmber(bobKey, bob)..remembered = true;
    final service =
        MessageService(identityService: signer, relayService: RelayService());
    final events = await wraps();
    final first = await service.decryptMessages(events.cast());
    expect(first.single.content, 'hello');
    expect(signer.prompts, 0);
    expect(signer.background, 2);
    final second = await service.decryptMessages(events.cast());
    expect(second.single.content, 'hello');
    expect(signer.background, 2);
  });
  test('missing permission never prompts in background and is not empty inbox',
      () async {
    final signer = FakeAmber(bobKey, bob);
    final service =
        MessageService(identityService: signer, relayService: RelayService());
    expect(await service.decryptMessages((await wraps()).cast()), isEmpty);
    expect(signer.prompts, 0);
    expect(service.amberLoadNotice, isNotNull);
  });
  test('rejection does not fall back to a foreground prompt', () async {
    final signer = FakeAmber(bobKey, bob)..rejected = true;
    final service =
        MessageService(identityService: signer, relayService: RelayService());
    expect(
        await service.decryptMessages((await wraps()).cast(),
            allowAmberPrompt: true),
        isEmpty);
    expect(signer.prompts, 0);
    expect(service.amberLoadNotice, isNotNull);
  });
  test('at most one foreground prompt per user load, with cooldown', () async {
    var now = DateTime(2026);
    final limiter = AmberMessagePromptLimiter(now: () => now);
    final signer = FakeAmber(bobKey, bob);
    final service = MessageService(
        identityService: signer,
        relayService: RelayService(),
        amberPromptLimiter: limiter);
    final events = await wraps();
    expect(await service.decryptMessages(events.cast(), allowAmberPrompt: true),
        isEmpty);
    expect(signer.prompts, 1);
    expect(service.amberLoadNotice, isNotNull);
    expect(await service.decryptMessages(events.cast(), allowAmberPrompt: true),
        isEmpty);
    expect(signer.prompts, 1);
    now = now.add(const Duration(seconds: 8));
    expect(
        (await service.decryptMessages(events.cast(), allowAmberPrompt: true))
            .single
            .content,
        'hello');
    expect(signer.prompts, 2);
  });
  test('account change during decrypt never returns messages', () async {
    final signer = FakeAmber(bobKey, bob)
      ..remembered = true
      ..switchDuringDecrypt = true;
    final service =
        MessageService(identityService: signer, relayService: RelayService());
    await expectLater(
        service.decryptMessages((await wraps()).cast()), throwsStateError);
    expect(signer.prompts, 0);
  });
  testWidgets('hidden Amber inbox does not start an automatic load',
      (tester) async {
    final signer = FakeAmber(bobKey, bob);
    final relay = CountingRelay();
    await tester.pumpWidget(MaterialApp(
      theme: MolStrTheme.forPreset(MolStrPreset.nightInk, MolStrFont.inter),
      home: IndexedStack(index: 0, children: [
        const Text('Another tab'),
        MessagesPage(
            identityService: signer,
            relayService: relay,
            relays: const ['wss://example.invalid'],
            pubkey: bob,
            identityType: IdentityType.amber,
            loadImages: false),
      ]),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(relay.queries, 0);
    expect(signer.prompts, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('switching to Amber explains explicit loading without prompting',
      (tester) async {
    final relay = CountingRelay();
    final first = FakeAmber(aliceKey, alice);
    final next = FakeAmber(bobKey, bob);
    Future<void> show(FakeAmber signer) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessagesPage(
            key: ValueKey((signer.pubkey, IdentityType.amber)),
            identityService: signer,
            relayService: relay,
            relays: const ['wss://example.invalid'],
            pubkey: signer.pubkey,
            identityType: IdentityType.amber,
            loadImages: false,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    await show(first);
    await show(next);
    expect(relay.queries, 0);
    expect(first.prompts + next.prompts, 0);
    expect(find.textContaining('For this signer account'), findsOneWidget);
    expect(find.text('Load messages'), findsOneWidget);
    await tester.tap(find.text('Load messages'));
    await tester.pumpAndSettle();
    expect(relay.queries, greaterThan(0));
    expect(next.prompts, 0, reason: 'empty inbox needs no decrypt approval');
    expect(find.text('No conversations yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
