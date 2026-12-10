import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/user_relays.dart';
import 'package:molstr/ui/widgets/account_switcher_sheet.dart';
import 'package:molstr/ui/widgets/molstr_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _IdentityService extends IdentityService {
  _IdentityService(this.account);
  final Identity account;
  @override
  Future<List<Identity>> listIdentities() async => [account];
  @override
  Future<Identity?> currentIdentity() async => account;
}

class _RelayService extends RelayService {
  _RelayService(this.events);
  final List<NostrEvent> events;
  bool accepts = true;
  @override
  Future<Map<String, String>> publishEvent(
          NostrEvent event, List<String> relays,
          {Duration timeout = const Duration(seconds: 5),
          void Function(String relay, String status)? onRelayResult}) async =>
      {for (final relay in relays) relay: accepts ? 'ok' : 'rejected'};
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      RelayQueryResult(events: events, respondingRelays: 1);
}

void main() {
  test('fresh installs get five defaults, saved lists stay unchanged',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = RelayService(preferences: prefs);
    expect(service.loadRelays(), [
      'wss://relay.damus.io',
      'wss://nos.lol',
      'wss://relay.primal.net',
      'wss://relay.nostr.net',
      'wss://relay.snort.social',
    ]);
    const custom = ['wss://example.test'];
    await service.saveRelays(custom);
    expect(service.loadRelays(), custom);
  });

  testWidgets(
      'account switcher selects latest metadata rather than last response',
      (tester) async {
    final pubkey = 'a' * 64;
    final identity = Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey));
    NostrEvent metadata(int createdAt, String picture) => NostrEvent(
          id: createdAt.toRadixString(16).padLeft(64, '0'),
          pubkey: pubkey,
          createdAt: createdAt,
          kind: 0,
          tags: const [],
          content: jsonEncode({'name': 'Alice', 'picture': picture}),
          sig: '0' * 128,
        );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AccountSwitcherSheet(
      identityService: _IdentityService(identity),
      activeIdentity: identity,
      onRefresh: () {},
      relayService: _RelayService([
        metadata(20, 'https://example.test/new.png'),
        metadata(10, 'https://example.test/old.png'),
      ]),
      relays: const ['wss://example.test'],
      loadImages: false,
    ))));
    await tester.pumpAndSettle();
    final avatar = tester.widget<MolStrAvatar>(find.byType(MolStrAvatar));
    expect(avatar.picture, 'https://example.test/new.png');
    expect(avatar.loadImages, false);
  });
  test('account relay import ignores relay lists from other authors', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final pubkey = 'a' * 64;
    final identity = Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey));
    NostrEvent relayList(String key, int timestamp, String url) => NostrEvent(
          id: timestamp.toRadixString(16).padLeft(64, '0'),
          pubkey: key,
          createdAt: timestamp,
          kind: 10002,
          tags: [
            ['r', url]
          ],
          content: '',
          sig: '0' * 128,
        );
    final service = UserRelayService(
      relayService: _RelayService([
        relayList('b' * 64, 30, 'wss://foreign.example'),
        relayList(pubkey, 20, 'wss://new.example'),
        relayList(pubkey, 10, 'wss://old.example'),
      ]),
      identityService: _IdentityService(identity),
      preferences: prefs,
    );
    final list = await service.fetchRelayList(
        pubkey: pubkey, selectedRelays: ['wss://source.example']);
    expect(list?.relaysForReading(), ['wss://new.example']);
  });

  test('NIP-65 import preserves both read and write relay URLs', () {
    final event = NostrEvent(
        id: '0' * 64,
        pubkey: 'a' * 64,
        createdAt: 1,
        kind: 10002,
        content: '',
        sig: '0' * 128,
        tags: [
          ['r', 'wss://read.example', 'read'],
          ['r', 'wss://write.example', 'write'],
          ['r', 'wss://both.example'],
        ]);
    final list = parseRelayListEvent(event);
    expect(
        list.readRelays.toSet(), {'wss://read.example', 'wss://both.example'});
    expect(list.writeRelays.toSet(),
        {'wss://write.example', 'wss://both.example'});
    expect(list.relaysForReading().toSet(),
        {'wss://read.example', 'wss://write.example', 'wss://both.example'});
  });

  test('successful user actions notify refresh, rejected actions do not',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final event = NostrEvent.sign(
        privateKeyHex: '77' * 32, kind: 1068, content: 'Poll', createdAt: 1);
    final identity = _SigningIdentity(
        Identity(pubkey: event.pubkey, npub: event.authorNpub));
    final relay = _RelayService([]);
    var notifications = 0;
    final interactions = Interactions(
        identityService: identity,
        relayService: relay,
        relays: const ['wss://example.test'],
        preferences: prefs,
        canSign: true,
        onPublished: () => notifications++);
    expect(await interactions.votePoll(event, ['0']), 1);
    expect(notifications, 1);
    relay.accepts = false;
    expect(await interactions.votePoll(event, ['1']), 0);
    expect(notifications, 1);
  });
}

class _SigningIdentity extends _IdentityService {
  _SigningIdentity(super.account);
  @override
  Future<NostrEvent> signEvent(
          {required int kind,
          required String content,
          List<List<String>> tags = const [],
          int? createdAt}) async =>
      NostrEvent.sign(
          privateKeyHex: '77' * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: createdAt ?? 1);
}
