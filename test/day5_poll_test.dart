import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/poll_results.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/render/poll_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async => null;
}

class _Relay extends RelayService {
  List<String> myVote = [];
  @override
  Future<PollResults> fetchPollResults(String pollId, List<String> relays,
          {String? myPubkey}) async =>
      PollResults(
        optionCounts: const {'0': 1},
        voterCount: 1,
        myResponses: myVote,
        voters: [
          PollVoter(pubkey: 'a' * 64, responses: const ['0'], createdAt: 1)
        ],
      );

  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      const RelayQueryResult(events: [], respondingRelays: 1);
}

class _Interactions extends Interactions {
  _Interactions(_Relay relay, SharedPreferences prefs)
      : super(
            identityService: _Identity(),
            relayService: relay,
            relays: const ['wss://test'],
            preferences: prefs,
            canSign: true);
  @override
  Future<int> votePoll(NostrEvent poll, List<String> responseCodes) async {
    (relayService as _Relay).myVote = List.of(responseCodes);
    return 1;
  }
}

void main() {
  testWidgets('results stay hidden until a vote and a vote can be changed',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay();
    final event = NostrEvent.sign(
        privateKeyHex: '77' * 32,
        kind: 1068,
        content: 'Pick one',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: InteractionsScope(
      interactions: _Interactions(relay, prefs),
      child: SingleChildScrollView(
          child: PollCard(
        poll: PollData(
            event: event,
            options: const [PollOption(0, 'First'), PollOption(1, 'Second')],
            multipleChoice: false),
        profile: null,
        provenance: '',
        loadImages: false,
      )),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsNothing);
    expect(find.text('Voters'), findsNothing);
    await tester.tap(find.text('Second'));
    await tester.tap(find.text('Vote'));
    await tester.pumpAndSettle();
    expect(find.text('Voters'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Change vote'), findsOneWidget);
    await tester.ensureVisible(find.text('Change vote'));
    await tester.tap(find.text('Change vote'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('First'));
    await tester.tap(find.text('First'));
    await tester.ensureVisible(find.text('Update vote'));
    await tester.tap(find.text('Update vote'));
    await tester.pumpAndSettle();
    expect(relay.myVote, ['0']);
  });
}
