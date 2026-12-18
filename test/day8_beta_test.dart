import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/material.dart';
import 'package:molstr/core/nostr/encrypted_attachment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/private_messages.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/messages/chat_page.dart';
import 'package:molstr/features/messages/message_service.dart';
import 'package:molstr/ui/render/note_card.dart';

class TestIdentity extends IdentityService {
  TestIdentity(this.key, this.type);
  final String key;
  final IdentityType type;
  String get pub => bip340.getPublicKey(key);
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: pub, npub: '', type: type);
  @override
  Future<String?> currentNsecHex() async => key;
}

class SendRelay extends RelayService {
  SendRelay(this.accept);
  final bool accept;
  final events = <NostrEvent>[];
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      const RelayQueryResult(events: [], respondingRelays: 1);
  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String relay, String status)? onRelayResult}) async {
    events.add(event);
    return {for (final relay in relays) relay: accept ? 'ok' : 'rejected'};
  }
}

class FakeMessages extends MessageService {
  FakeMessages(
      IdentityService identity, RelayService relay, this.message, this.accept)
      : super(identityService: identity, relayService: relay);
  final PrivateMessage message;
  final bool accept;
  bool returnsSentOnLoad = false;
  int loadCalls = 0;
  @override
  Future<SendResult> sendMessage(
          {required String senderPubkey,
          required String partnerPubkey,
          required String content,
          required List<String> relays,
          EncryptedAttachment? attachment}) async =>
      SendResult(
          recipientAccepted: accept ? 1 : 0,
          selfAccepted: accept ? 1 : 0,
          relaysTried: 1,
          message: accept ? message : null);
  @override
  Future<List<PrivateMessage>> loadMessages(
          {required String pubkey,
          required List<String> relays,
          void Function(String)? onStatus,
          bool allowAmberPrompt = false,
          bool Function()? shouldContinue}) async =>
      _loaded();
  List<PrivateMessage> _loaded() {
    loadCalls++;
    return returnsSentOnLoad ? [message] : [];
  }
}

void main() {
  final key = List.filled(32, '1a').join();
  final other = bip340.getPublicKey(List.filled(32, '2b').join());
  test('sent copy matches the actual rumor and only exists after acceptance',
      () async {
    final identity = TestIdentity(key, IdentityType.localKey);
    final relay = SendRelay(true);
    final result =
        await MessageService(identityService: identity, relayService: relay)
            .sendMessage(
                senderPubkey: identity.pub,
                partnerPubkey: other,
                content: 'hello test',
                relays: ['wss://example.invalid']);
    expect(result.deliveredToPartner, isTrue);
    final selfWrap = relay.events.firstWhere((event) =>
        event.tags.any((tag) => tag.length > 1 && tag[1] == identity.pub));
    final actual = await unwrapPrivateMessage(
        giftWrap: selfWrap, myPrivateKeyHex: key, myPubkey: identity.pub);
    expect(result.message!.id, actual!.id);
    expect(result.message!.content, actual.content);
    final rejected = await MessageService(
            identityService: identity, relayService: SendRelay(false))
        .sendMessage(
            senderPubkey: identity.pub,
            partnerPubkey: other,
            content: 'hello test',
            relays: ['wss://example.invalid']);
    expect(rejected.message, isNull);
  });
  test(
      'file and follow-up text remain separate encrypted rumors for recipient and self',
      () async {
    final identity = TestIdentity(key, IdentityType.localKey);
    final relay = SendRelay(true);
    final service =
        MessageService(identityService: identity, relayService: relay);
    final prepared =
        await PreparedAttachment.encrypt([1, 2, 3, 4], 'image/png');
    final file = prepared.atUrl('https://example.com/encrypted.bin');
    await service.sendMessage(
        senderPubkey: identity.pub,
        partnerPubkey: other,
        content: file.url,
        attachment: file,
        relays: ['wss://example.invalid']);
    await service.sendMessage(
        senderPubkey: identity.pub,
        partnerPubkey: other,
        content: 'Accompanying private text',
        relays: ['wss://example.invalid']);
    expect(relay.events.length, 4);
    for (final recipient in [
      (pub: identity.pub, key: key),
      (pub: other, key: '2b' * 32)
    ]) {
      final wraps = relay.events
          .where((event) => event.tags
              .any((t) => t.length > 1 && t[0] == 'p' && t[1] == recipient.pub))
          .toList();
      final first = await unwrapPrivateMessage(
          giftWrap: wraps[0],
          myPrivateKeyHex: recipient.key,
          myPubkey: recipient.pub);
      final second = await unwrapPrivateMessage(
          giftWrap: wraps[1],
          myPrivateKeyHex: recipient.key,
          myPubkey: recipient.pub);
      expect(first!.content, file.url);
      expect(first.attachment!.keyHex, file.keyHex);
      expect(second!.content, 'Accompanying private text');
      expect(second.attachment, isNull);
      expect(first.id, isNot(second.id));
      for (final wrap in wraps) {
        expect(wrap.content, isNot(contains('Accompanying private text')));
        expect(wrap.content, isNot(contains(file.keyHex)));
      }
    }
  });
  testWidgets(
      'Amber sent message appears without refresh and is not duplicated on reload',
      (tester) async {
    final identity = TestIdentity(key, IdentityType.amber);
    final relay = SendRelay(true);
    final message = PrivateMessage(
        id: 'id',
        senderPubkey: identity.pub,
        recipients: [other],
        content: 'sent immediately',
        createdAt: 1700000000,
        giftWrapId: 'wrap');
    final service = FakeMessages(identity, relay, message, true);
    await tester.pumpWidget(MaterialApp(
        home: ChatPage(
            partnerPubkey: other,
            identityService: identity,
            relayService: relay,
            relays: [],
            loadImages: false,
            messageService: service)));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'sent immediately');
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('sent immediately'), findsOneWidget);
    service.returnsSentOnLoad = true;
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('sent immediately'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Remote signer send does not trigger automatic decrypt loading',
      (tester) async {
    final identity = TestIdentity(key, IdentityType.bunker);
    final relay = SendRelay(true);
    final message = PrivateMessage(
        id: 'id',
        senderPubkey: identity.pub,
        recipients: [other],
        content: 'sent immediately',
        createdAt: 1700000000,
        giftWrapId: 'wrap');
    final service = FakeMessages(identity, relay, message, true);
    await tester.pumpWidget(MaterialApp(
        home: ChatPage(
            partnerPubkey: other,
            identityService: identity,
            relayService: relay,
            relays: [],
            loadImages: false,
            messageService: service)));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'sent immediately');
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('sent immediately'), findsOneWidget);
    expect(service.loadCalls, 0);
    service.returnsSentOnLoad = true;
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('sent immediately'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'narrow chat offers encrypted image/video and local emoji insertion',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final identity = TestIdentity(key, IdentityType.bunker);
    final relay = SendRelay(true);
    final message = PrivateMessage(
        id: 'id',
        senderPubkey: identity.pub,
        recipients: [other],
        content: '',
        createdAt: 1,
        giftWrapId: 'wrap');
    final service = FakeMessages(identity, relay, message, true);
    await tester.pumpWidget(MaterialApp(
        home: ChatPage(
            partnerPubkey: other,
            identityService: identity,
            relayService: relay,
            relays: const [],
            loadImages: false,
            messageService: service)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Attach encrypted image'), findsOneWidget);
    expect(find.byTooltip('Attach encrypted video'), findsOneWidget);
    await tester.tap(find.byTooltip('Insert emoji'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('💜'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '💜');
    expect(service.loadCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rejected send keeps the draft and never shows a sent status',
      (tester) async {
    final identity = TestIdentity(key, IdentityType.amber);
    final relay = SendRelay(false);
    final message = PrivateMessage(
        id: 'id',
        senderPubkey: identity.pub,
        recipients: [other],
        content: 'unsent',
        createdAt: 1,
        giftWrapId: 'wrap');
    final service = FakeMessages(identity, relay, message, false);
    await tester.pumpWidget(MaterialApp(
        home: ChatPage(
            partnerPubkey: other,
            identityService: identity,
            relayService: relay,
            relays: [],
            loadImages: false,
            messageService: service)));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'unsent');
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'unsent');
    expect(find.textContaining('Delivery was not confirmed'), findsWidgets);
    expect(find.textContaining('Sent. Tap Refresh'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('zapper avatars fit narrow cards and expose attribution details',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final senders = List.generate(
        12,
        (i) => ZapSenderInfo(
            pubkey: 'a' * 64, name: 'Zapper $i with a long name', sats: i + 1));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 180,
                    child: Wrap(children: [
                      ZapSenderAvatars(
                          senders: senders,
                          recipient: 'Alice',
                          loadImages: false)
                    ]))))));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    expect(find.text('Observed zaps to Alice'), findsOneWidget);
    expect(find.text('Zapper 0 with a long name'), findsOneWidget);
    expect(find.text('1 sats · zap request'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
