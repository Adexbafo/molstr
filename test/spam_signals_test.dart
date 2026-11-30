import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/feed_curation.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';

ProfileMetadata profileFor(String pubkey) => ProfileMetadata(
      pubkey: pubkey,
      createdAt: 1700000000,
      name: 'Someone',
    );

FeedResult feedWith(List<NostrEvent> notes, {Set<String> profiles = const {}}) {
  return FeedResult(
    notes: notes,
    polls: const [],
    articles: const [],
    profiles: {for (final p in profiles) p: profileFor(p)},
    noteRelays: const {},
    connectedRelays: const ['wss://relays.example'],
    failedRelays: const [],
  );
}

NostrEvent note(String key, String text, int at) => NostrEvent.sign(
      privateKeyHex: key,
      kind: 1,
      content: text,
      createdAt: at,
    );

void main() {
  final botKey = List.filled(32, '9b').join();
  final trustedKey = List.filled(32, '7d').join();

  test('no-profile notes match the hideNoProfile rule', () {
    final bot = note(botKey, 'claim free eth', 1700000000);
    final feed = feedWith([bot]);

    final signals = spamSignalsFor(
      note: bot,
      result: feed,
      trustedAuthors: null,
    );

    expect(signals.hasProfile, isFalse);
    expect(
      matchesSpamRules(
        signals: signals,
        hideNoProfile: true,
        hideLowSocial: false,
        minRepeats: 2,
      ),
      isTrue,
    );
  });

  test('identical copies from one author match the repeat rule', () {
    final a = note(botKey, 'airdrop now', 1700000000);
    final b = note(botKey, 'airdrop now', 1700000005);
    final feed = feedWith([a, b]);

    final signals = spamSignalsFor(
      note: a,
      result: feed,
      trustedAuthors: null,
    );

    expect(signals.identicalCopiesObserved, 2);
    expect(
      matchesSpamRules(
        signals: signals,
        hideNoProfile: false,
        hideLowSocial: true,
        minRepeats: 2,
      ),
      isTrue,
    );
  });

  test('trusted authors are never hidden, even with no profile', () {
    final trusted = note(trustedKey, 'gm', 1700000000);
    final feed = feedWith([trusted]);

    final signals = spamSignalsFor(
      note: trusted,
      result: feed,
      trustedAuthors: {trusted.pubkey},
    );

    expect(
      matchesSpamRules(
        signals: signals,
        hideNoProfile: true,
        hideLowSocial: true,
        minRepeats: 1,
      ),
      isFalse,
    );
  });
}
