import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/material.dart';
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
  @override
  Future<SendResult> sendMessage(
          {required String senderPubkey,
          required String partnerPubkey,
          required String content,
          required List<String> relays}) async =>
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
      returnsSentOnLoad ? [message] : [];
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
    expect(find.textContaining('Delivery was not confirmed'), findsOneWidget);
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
