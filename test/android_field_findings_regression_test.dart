import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/feed_curation.dart';
import 'package:molstr/core/nostr/game_listing.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/user_relays.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_inspection.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_service.dart';
import 'package:molstr/features/composer/note_composer_page.dart';
import 'package:molstr/features/games/games_page.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/main.dart';
import 'package:molstr/ui/payments/zap_sheet.dart';
import 'package:molstr/ui/render/thread_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/theme/system_font_resolver.dart';
import 'package:molstr/ui/widgets/wot_badge.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _fixtureDir = 'test/fixtures/zap_validation';
const String _fixtureSenderPubkey =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
const String _fixtureRecipientPubkey =
    '4f355bdcb7cc0af728ef3cceb9615d90684bb5b2ca5f859ab0f0b704075871aa';

/// Genuine LDK (`lightning-invoice` + `secp256k1`) signed mainnet 21-sat
/// BOLT11 invoice committing `test/fixtures/zap_validation/request.json`
/// literally in BOLT11 `d` (`type=13`), matching Wallet of Satoshi's
/// `livingroomofsatoshi.com` callback behavior (`gm`).
const String _literalDescriptionInvoice =
    'lnbc210n1pj48ugzdmh0v3xjepz8g3rvvfhxdjkgctxxask2d3kx56xxdenx4jxywf5xyexz'
    've4vymrwvtpx5exxcmyv5crgdnx89jn2dfnxuerze35v33rve3nxsurqefjxc3zcgnsw43xk'
    'eteygazyvnrxp3rwcmx8y6nxv35vycrwepsx5enjwrzxg6rqvfhx3jxxvrrxf3x2dp5x3jrj'
    'dnzxy6njctpxe3nwe3hvgck2d3k8qmrsvpe8ycjytpzvdex2ct5v4j97ct5ygarzdesxqcrq'
    'vpsxqcjcgntd9hxgg368ymnxdpvyf6xzemnyga9kkezwq3zcg35vcen2dtzv33kydmrvvcxz'
    'e3hxgux2e3nvd3k2c3exccn2epexqmrsdrzvg6kyvnrvy6kvwp489skyvrxxp3rwvp5xqmn2'
    'wphx9skzgja93djyefz9s3rwd3evf3rxdpnxgcnjdn9x56nzvpjvesk2v33vscxyvnxvyckx'
    'venxgerjdf3vc6k2v3exa3nje3evdjnjwtpx5exzd3ex9snzv3cvy396tzmyfsk6mm4de6zy'
    'tpzxgcnqvpsyfwjckezwfjkcctewv3zcgnhwden5te0wfjkccte9ejhsctdwpkx2tnrdakjy'
    'h2a9s3xxmmww3jkuapz8g39getnwss85ctsygkzyumfvu3r5g3kvgunvc34xuukvdmyxumxz'
    'ef4vccngefjvgmnwc3nvyunvefcvejrzcfkvcerjvpkx4jxvvnrxqmkgcfexyunxefjxf3rv'
    'vrx8ymrxef3x5uxverzxvuxvwf5x56kxdfk89jnxvfhxgukyd35v33rxcfev5mrqdek8ymn2'
    'dfsxgcrwces8ycrzvrzvvexzvn9xdjnwdenx3nzylgpp5ssfx6rwc2qvehc5syx4dhthx3ju'
    '3nyz8k89hajvffhd3udtz0q7qsp5qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvps'
    'xqcrqvps9qrsgqcqpjnp4qvdcf32k0vfxgsyet5ldt246q4jaw8scx3sysx0lnstlt6w4m5r'
    'c72k5uh707usjyglkl442tqv3w9tet5rej5j8lqdzc8q2k8c53nswkhe8uv7fewlpnehuyj7'
    'pnthnk9gldmdmyrq8dmjyyttswvp5ej9qqdkwnde';

const String _senderSk =
    '1111111111111111111111111111111111111111111111111111111111111111';
const String _friendSk =
    '3333333333333333333333333333333333333333333333333333333333333333';
const String _fofSk =
    '4444444444444444444444444444444444444444444444444444444444444444';
const String _strangerSk =
    '5555555555555555555555555555555555555555555555555555555555555555';
const String _mutedSk =
    '6666666666666666666666666666666666666666666666666666666666666666';

String _pubkeyOf(String sk) =>
    NostrEvent.sign(privateKeyHex: sk, kind: 1, content: '').pubkey;

String _readFixture(String name) =>
    File('$_fixtureDir/$name').readAsStringSync();

NostrEvent _fixtureEvent(String name) => NostrEvent.fromJsonVerified(
      jsonDecode(_readFixture(name)) as Map<String, dynamic>,
    )!;

class _StubZapLookup implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  _StubZapLookup({required this.onDiscovery, required this.onCallback});

  final ZapProviderLookupResponse Function(Uri url) onDiscovery;
  final ZapProviderLookupResponse Function({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) onCallback;

  @override
  ZapProviderLookupOperation start(Uri url) => _DoneOp(onDiscovery(url));

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) =>
      _DoneOp(
        onCallback(
          callback: callback,
          amountMsats: amountMsats,
          requestJson: requestJson,
        ),
      );
}

class _DoneOp implements ZapProviderLookupOperation {
  _DoneOp(ZapProviderLookupResponse response)
      : result = Future<ZapProviderLookupResponse>.value(response);

  @override
  final Future<ZapProviderLookupResponse> result;

  @override
  void cancel() {}
}

class _FakeIdentityService extends IdentityService {
  _FakeIdentityService({this.identity, String? signingKey})
      : _signingKey = signingKey;

  final Identity? identity;
  final String? _signingKey;
  int signEventCalls = 0;

  @override
  Future<Identity?> currentIdentity() async => identity;

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) async {
    signEventCalls++;
    return NostrEvent.sign(
      privateKeyHex: _signingKey ?? _senderSk,
      kind: kind,
      content: content,
      tags: tags,
      createdAt: createdAt ?? 1700000500,
    );
  }
}

class _FakeRelayService extends RelayService {
  _FakeRelayService({
    super.preferences,
    this.globalNotes = const [],
    this.authorFeedNotes = const [],
    this.profiles = const {},
    this.queryHandler,
    this.interactionsResult,
    this.engagementByNoteId = const {},
    this.publishResponses = const [],
  });

  final List<NostrEvent> globalNotes;
  final List<NostrEvent> authorFeedNotes;
  final Map<String, ProfileMetadata> profiles;
  final Future<RelayQueryResult> Function(
    Map<String, dynamic> filter,
    List<String> relays,
  )? queryHandler;
  final NoteInteractions? interactionsResult;
  final Map<String, NoteEngagement> engagementByNoteId;
  final List<Map<String, String>> publishResponses;

  int fetchFeedCalls = 0;
  int authorFeedCalls = 0;
  int publishCalls = 0;

  @override
  List<String> loadRelays() => const ['wss://relay.damus.io'];

  @override
  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    List<String>? authors,
    void Function(String status)? onStatus,
  }) async {
    if (authors != null) {
      authorFeedCalls++;
      final allowed = authors.map((a) => a.toLowerCase()).toSet();
      final matched = authorFeedNotes
          .where((n) => allowed.contains(n.pubkey.toLowerCase()))
          .toList();
      return FeedResult(
        notes: matched,
        profiles: profiles,
        noteRelays: {
          for (final n in matched) n.id: {'wss://relay.damus.io'},
        },
        connectedRelays: relays,
        failedRelays: const [],
      );
    }
    fetchFeedCalls++;
    return FeedResult(
      notes: globalNotes,
      profiles: profiles,
      noteRelays: {
        for (final n in globalNotes) n.id: {'wss://relay.damus.io'},
      },
      connectedRelays: relays,
      failedRelays: const [],
    );
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
    Iterable<String> noteIds,
    List<String> relays, {
    void Function(Map<String, NoteEngagement> partial)? onPartial,
  }) async {
    final out = <String, NoteEngagement>{
      for (final id in noteIds)
        if (engagementByNoteId.containsKey(id)) id: engagementByNoteId[id]!,
    };
    onPartial?.call(out);
    return out;
  }

  @override
  Future<NoteInteractions> fetchNoteInteractions(
    String eventId,
    List<String> relays,
  ) async {
    return interactionsResult ??
        NoteInteractions(
          replies: const [],
          likes: const [],
          reposts: const [],
          quotes: const [],
          zaps: const [],
          profiles: profiles,
          eventRelays: const {},
          connectedRelays: relays,
          failedRelays: const [],
        );
  }

  @override
  Future<List<NostrEvent>> fetchEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async =>
      const [];

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    if (queryHandler != null) {
      return queryHandler!(filter, relays);
    }
    return RelayQueryResult(
      events: const [],
      respondingRelays: relays.length,
    );
  }

  @override
  Future<RelayQueryResult> queryEventsMulti(
    List<Map<String, dynamic>> filters,
    List<String> relays,
  ) async {
    final merged = <String, NostrEvent>{};
    var responding = 0;
    for (final f in filters) {
      final res = await queryEvents(f, relays);
      if (res.respondingRelays > responding) {
        responding = res.respondingRelays;
      }
      for (final e in res.events) {
        merged[e.id] = e;
      }
    }
    return RelayQueryResult(
      events: merged.values.toList(),
      respondingRelays: responding,
    );
  }

  @override
  Future<Map<String, String>> publishEvent(
    NostrEvent event,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String relay, String status)? onRelayResult,
  }) async {
    final index = publishCalls++;
    final map = index < publishResponses.length
        ? publishResponses[index]
        : {for (final r in relays) r: 'ok'};
    for (final entry in map.entries) {
      onRelayResult?.call(entry.key, entry.value);
    }
    return map;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Finding #1 — Account persistence & explicit Home connection', () {
    test('IdentityService normalizes mixed-case stored Amber pubkeys',
        () async {
      final upperPub = _pubkeyOf(_senderSk).toUpperCase();
      FlutterSecureStorage.setMockInitialValues({
        'molstr.accounts.list': jsonEncode([upperPub]),
        'molstr.active.pubkey': upperPub,
        'molstr.identity.type.$upperPub': 'amber',
        'molstr.amber.package.$upperPub': 'com.greenart7c3.nostrsigner',
      });

      final service = IdentityService(storage: const FlutterSecureStorage());
      final restored = await service.currentIdentity();
      expect(restored, isNotNull);
      expect(restored!.type, IdentityType.amber);
      expect(restored.pubkey, upperPub.toLowerCase());
    });

    testWidgets(
        'cold start keeps Home connect prompt even with identity and saved session',
        (tester) async {
      final mePub = _pubkeyOf(_senderSk);
      final friendPub = _pubkeyOf(_friendSk);
      final note = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 1,
        content: 'Manually loaded note after cold restart',
        createdAt: 1700000100,
      );

      SharedPreferences.setMockInitialValues({
        'onboarding.introDone': true,
        'molstr.home.connected': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final tor = TorProxyService(preferences: prefs);
      final relayService = _FakeRelayService(
        preferences: prefs,
        globalNotes: [note],
        profiles: {
          friendPub: ProfileMetadata(
            pubkey: friendPub,
            name: 'Alice',
            createdAt: 1700000000,
          ),
        },
      );
      final identityService = _FakeIdentityService(
        identity: Identity(
          pubkey: mePub,
          npub: Nip19.npubFromHex(mePub),
          type: IdentityType.amber,
        ),
      );

      await tester.pumpWidget(
        MolStrApp(
          preferences: prefs,
          torProxyService: tor,
          relayServiceOverride: relayService,
          identityServiceOverride: identityService,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Connect & load recent notes'), findsOneWidget);
      expect(
          find.text('Manually loaded note after cold restart'), findsNothing);
      // The profile tab may load independently. This assertion concerns Home.
      expect(relayService.fetchFeedCalls, 0);
      await tester.tap(find.text('Connect & load recent notes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
          find.text('Manually loaded note after cold restart'), findsOneWidget);
      expect(relayService.fetchFeedCalls, greaterThanOrEqualTo(1));

      // Unmount MolStrApp cleanly so LiveSubscription/Notifications timers cancel.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Finding #2 — External-wallet zaps (WoS, Primal, & Tor 403/429 UX)',
      () {
    final wallNow = DateTime.fromMillisecondsSinceEpoch(
      1700000100 * 1000,
      isUtc: true,
    );

    test(
        'Wallet of Satoshi style LUD-16 (BOLT11 d=requestJson) succeeds as nip57RequestCommitted',
        () async {
      final targetNote = _fixtureEvent('target.json');
      final fixtureRequest = _fixtureEvent('request.json');
      final stub = _StubZapLookup(
        onDiscovery: (_) => ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({
            'callback': 'https://livingroomofsatoshi.com/api/v1/lnurl/payreq/x',
            'minSendable': 1000,
            'maxSendable': 100000000,
            'metadata': '[["text/plain","Pay gm"]]',
            'allowsNostr': true,
            'nostrPubkey':
                'be1d89794bf92de5dd64c1e60f6a2c70c140abac9932418fee30c5c637fe9479',
          }),
        ),
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({
            'status': 'OK',
            'pr': _literalDescriptionInvoice,
          }),
        ),
      );

      final quote = await acquireExternalWalletZapQuote(
        sats: 21,
        comment: 'Test zap',
        recipientLud16: 'brashfoster340@walletofsatoshi.com',
        recipientPubkeyHex: _fixtureRecipientPubkey,
        noteEvent: targetNote,
        relays: const ['wss://relay.example.com'],
        readActiveSenderPubkey: () async => _fixtureSenderPubkey,
        signZapRequest: ({required content, required tags}) async =>
            fixtureRequest,
        discoveryLookupOverride: stub,
        callbackLookupOverride: stub,
        routingGenerationOverride: () => 1,
        isRouteReadyOverride: () => true,
        clock: () => wallNow,
      );

      expect(quote.invoice, _literalDescriptionInvoice);
      expect(
        quote.commitmentKind,
        ExternalZapCommitmentKind.nip57RequestCommitted,
      );
    });

    test(
        'Primal style proxy (allowsNostr=true, static upstream h hash) succeeds for external wallet while NWC preflight stays strict',
        () async {
      final targetNote = _fixtureEvent('target.json');
      final fixtureRequest = _fixtureEvent('request.json');
      final requestJson = _readFixture('request.json');
      final proxiedInvoice = _readFixture('wrong-description.txt').trim();

      final stub = _StubZapLookup(
        onDiscovery: (_) => ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({
            'callback': 'https://primal.net/lnurlp/willycooper/callback',
            'minSendable': 1000,
            'maxSendable': 100000000,
            'metadata':
                '[["text/identifier","willycooper@primal.net"],["text/plain","Sats"]]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        ),
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({'status': 'OK', 'pr': proxiedInvoice}),
        ),
      );

      final quote = await acquireExternalWalletZapQuote(
        sats: 21,
        comment: 'Test zap',
        recipientLud16: 'willycooper@primal.net',
        recipientPubkeyHex: _fixtureRecipientPubkey,
        noteEvent: targetNote,
        relays: const ['wss://relay.example.com'],
        readActiveSenderPubkey: () async => _fixtureSenderPubkey,
        signZapRequest: ({required content, required tags}) async =>
            fixtureRequest,
        discoveryLookupOverride: stub,
        callbackLookupOverride: stub,
        routingGenerationOverride: () => 1,
        isRouteReadyOverride: () => true,
        clock: () => wallNow,
      );

      expect(quote.invoice, proxiedInvoice);
      expect(quote.commitmentKind, ExternalZapCommitmentKind.providerProxied);

      // Autonomous NWC auto-pay preflight remains strictly fail-closed!
      expect(
        () => preflightZapInvoice(
          invoice: proxiedInvoice,
          expectedMsats: 21000,
          requestJson: requestJson,
          now: wallNow,
        ),
        throwsFormatException,
      );
    });

    testWidgets(
        'ZapSheet surfaces Orbot New Identity circuit guidance on Tor HTTP 403',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'privacy.torProxy': jsonEncode({
          'enabled': true,
          'host': '127.0.0.1',
          'port': 9050,
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final tor = TorProxyService(preferences: prefs);
      final mePub = _pubkeyOf(_senderSk);

      final stub = _StubZapLookup(
        onDiscovery: (_) => const ZapProviderLookupResponse(
          statusCode: 403,
          body: 'Forbidden',
        ),
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            const ZapProviderLookupResponse(statusCode: 403, body: ''),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ZapSheet(
              recipientName: 'Willy',
              recipientLud16: 'willycooper@primal.net',
              recipientPubkeyHex: _fixtureRecipientPubkey,
              noteEvent: null,
              relays: const ['wss://relay.primal.net'],
              relayService: _FakeRelayService(preferences: prefs),
              identityService: _FakeIdentityService(
                identity: Identity(
                  pubkey: mePub,
                  npub: Nip19.npubFromHex(mePub),
                ),
              ),
              torProxyService: tor,
              discoveryLookupOverride: stub,
              callbackLookupOverride: stub,
              routingGenerationOverride: () => 1,
              isRouteReadyOverride: () => true,
            ),
          ),
        ),
      );

      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pumpAndSettle();

      expect(
        find.text('Lightning address lookup failed (403).'),
        findsOneWidget,
      );
      expect(find.textContaining('New Identity in Orbot'), findsOneWidget);
    });
  });

  group('Finding #3 — Pre-seeded Default Global Relays', () {
    test('loads all 5 default global/directory relays when unset', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final loaded = UserRelayService.loadGlobalRelaysFrom(prefs);
      expect(
        loaded,
        equals(const [
          'wss://purplepag.es',
          'wss://relay.damus.io',
          'wss://relay.primal.net',
          'wss://nos.lol',
          'wss://relay.nos.social',
        ]),
      );

      await prefs.setStringList('molstr.relays.global', const []);
      expect(UserRelayService.loadGlobalRelaysFrom(prefs), isEmpty);
    });
  });

  group('Finding #4 — Thread child counts & liked/reposted count floor', () {
    testWidgets(
        'NoteCard floors like count to >= 1 when liked and ThreadPage renders child reply counts',
        (tester) async {
      final mePub = _pubkeyOf(_senderSk);
      final authorPub = _pubkeyOf(_friendSk);
      final rootNote = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 1,
        content: 'Root thread note',
        createdAt: 1700000100,
      );
      final replyNote = NostrEvent.sign(
        privateKeyHex: _fofSk,
        kind: 1,
        content: 'Child reply with observed counts',
        tags: [
          ['e', rootNote.id, '', 'root'],
        ],
        createdAt: 1700000200,
      );

      SharedPreferences.setMockInitialValues({
        'molstr.interactions.liked': [replyNote.id],
      });
      final prefs = await SharedPreferences.getInstance();
      final tor = TorProxyService(preferences: prefs);
      final authorProfile = ProfileMetadata(
        pubkey: authorPub,
        name: 'Alice',
        createdAt: 1700000000,
      );
      final relayService = _FakeRelayService(
        preferences: prefs,
        interactionsResult: NoteInteractions(
          replies: [replyNote],
          likes: const [],
          reposts: const [],
          quotes: const [],
          zaps: const [],
          profiles: {authorPub: authorProfile},
          eventRelays: {
            replyNote.id: {'wss://relay.damus.io'},
          },
          connectedRelays: const ['wss://relay.damus.io'],
          failedRelays: const [],
        ),
        engagementByNoteId: {
          replyNote.id: const NoteEngagement(
            replies: 3,
            reposts: 0,
            quotes: 2,
            likes: 0,
          ),
        },
      );
      final interactions = Interactions(
        identityService: _FakeIdentityService(
          identity: Identity(pubkey: mePub, npub: Nip19.npubFromHex(mePub)),
        ),
        relayService: relayService,
        relays: const ['wss://relay.damus.io'],
        preferences: prefs,
        canSign: true,
        torProxyService: tor,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: InteractionsScope(
            interactions: interactions,
            child: ThreadPage(
              parent: rootNote,
              parentProfile: authorProfile,
              interactions: interactions,
              loadImages: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Child reply with observed counts'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });
  });

  group('Finding #5 — Hardened 2-hop Web of Trust & WoT score badges', () {
    test(
        'loadWebOfTrustSnapshot falls back to directory relays, excludes muted pubkeys, and scores 2-hop mutuals',
        () async {
      final mePub = _pubkeyOf(_senderSk);
      final friendPub = _pubkeyOf(_friendSk);
      final fofPub = _pubkeyOf(_fofSk);
      final mutedPub = _pubkeyOf(_mutedSk);

      SharedPreferences.setMockInitialValues({
        'molstr.lists.v1.10000.$mePub': [mutedPub],
      });
      final prefs = await SharedPreferences.getInstance();

      final myContacts = NostrEvent.sign(
        privateKeyHex: _senderSk,
        kind: 3,
        content: '',
        tags: [
          ['p', friendPub],
        ],
        createdAt: 1700000100,
      );
      final friendContacts = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 3,
        content: '',
        tags: [
          ['p', fofPub],
          ['p', mutedPub],
        ],
        createdAt: 1700000200,
      );

      final relayService = _FakeRelayService(
        preferences: prefs,
        queryHandler: (filter, relays) async {
          if (!relays.contains('wss://purplepag.es')) {
            return RelayQueryResult(
              events: const [],
              respondingRelays: relays.length,
            );
          }
          final authors = (filter['authors'] as List).cast<String>();
          final out = <NostrEvent>[
            if (authors.contains(mePub)) myContacts,
            if (authors.contains(friendPub)) friendContacts,
          ];
          return RelayQueryResult(
            events: out,
            respondingRelays: relays.length,
          );
        },
      );

      final snapshot = await loadWebOfTrustSnapshot(
        relayService: relayService,
        viewer: mePub,
        relays: const ['wss://custom-empty-relay.example'],
        preferences: prefs,
      );

      expect(snapshot, isNotNull);
      expect(snapshot!.trustedAuthors.contains(friendPub), isTrue);
      expect(snapshot.trustedAuthors.contains(fofPub), isTrue);
      expect(snapshot.trustedAuthors.contains(mutedPub), isFalse);
      expect(snapshot.scoreFor(friendPub).tier, WebOfTrustTier.directFollow);
      expect(snapshot.scoreFor(friendPub).score, 100);
      expect(snapshot.scoreFor(fofPub).tier, WebOfTrustTier.secondHop);
      expect(snapshot.scoreFor(fofPub).mutualFollows, 1);
      expect(snapshot.scoreFor(mutedPub).tier, WebOfTrustTier.muted);
      expect(snapshot.scoreFor(mutedPub).score, 0);
    });

    testWidgets(
        'HomeFeedPage WoT filter fetches trusted-author notes even when global firehose is 100% strangers, and renders WotBadge',
        (tester) async {
      final mePub = _pubkeyOf(_senderSk);
      final friendPub = _pubkeyOf(_friendSk);
      final fofPub = _pubkeyOf(_fofSk);

      final strangerNote = NostrEvent.sign(
        privateKeyHex: _strangerSk,
        kind: 1,
        content: 'Random firehose stranger note',
        createdAt: 1700000100,
      );
      final fofNote = NostrEvent.sign(
        privateKeyHex: _fofSk,
        kind: 1,
        content: 'Trusted 2-hop friend note',
        createdAt: 1700000200,
      );

      final snapshot = buildWebOfTrustSnapshot(
        viewer: mePub,
        follows: {friendPub},
        verifiedLists: [
          NostrEvent.sign(
            privateKeyHex: _friendSk,
            kind: 3,
            content: '',
            tags: [
              ['p', fofPub],
            ],
            createdAt: 1700000050,
          ),
        ],
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await snapshot.saveToPreferences(prefs);
      final tor = TorProxyService(preferences: prefs);

      final relayService = _FakeRelayService(
        preferences: prefs,
        globalNotes: [strangerNote],
        authorFeedNotes: [fofNote],
        profiles: {
          fofPub: ProfileMetadata(
            pubkey: fofPub,
            name: 'Bob FoF',
            createdAt: 1700000000,
          ),
        },
        queryHandler: (filter, relays) async => const RelayQueryResult(
          events: [],
          respondingRelays: 0,
        ),
      );
      final interactions = Interactions(
        identityService: _FakeIdentityService(
          identity: Identity(pubkey: mePub, npub: Nip19.npubFromHex(mePub)),
        ),
        relayService: relayService,
        relays: const ['wss://relay.damus.io'],
        preferences: prefs,
        canSign: true,
        torProxyService: tor,
        wotSnapshot: snapshot,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: InteractionsScope(
            interactions: interactions,
            child: Scaffold(
              body: HomeFeedPage(
                relays: const ['wss://relay.damus.io'],
                relayService: relayService,
                onOpenRelaySettings: () {},
                loadImages: false,
                refreshToken: 1,
                viewerPubkey: mePub,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Web of Trust only'));
      await tester.pumpAndSettle();

      expect(relayService.authorFeedCalls, greaterThanOrEqualTo(1));
      expect(find.text('Trusted 2-hop friend note'), findsOneWidget);
      expect(find.text('Random firehose stranger note'), findsNothing);
      expect(find.byType(WotBadge), findsWidgets);
      expect(find.text('WoT 40'), findsOneWidget);
    });
  });

  group('Finding #6 — System default font inheritance on Android & Linux', () {
    tearDown(() {
      MolStrTheme.detectedSystemFontFamily = null;
      debugDefaultTargetPlatformOverride = null;
    });

    test('System default never falls back to bundled Inter and honors OS font',
        () {
      expect(MolStrFont.system.fallback, isNot(contains('Inter')));
      expect(
        MolStrFont.system.fallback,
        equals(const ['system-ui', 'sans-serif']),
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final androidTheme =
          MolStrTheme.forPreset(MolStrPreset.nightInk, MolStrFont.system);
      expect(androidTheme.textTheme.bodyMedium?.fontFamily, 'sans-serif');

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      MolStrTheme.detectedSystemFontFamily = parseGtkSettingsIniFont(
        '[Settings]\ngtk-font-name=Cantarell Regular 11\n',
      );
      expect(MolStrTheme.detectedSystemFontFamily, 'Cantarell');
      final linuxTheme =
          MolStrTheme.forPreset(MolStrPreset.nightInk, MolStrFont.system);
      expect(linuxTheme.textTheme.bodyMedium?.fontFamily, 'Cantarell');
    });
  });

  group('Finding #7 — Note publish retry & cached signed-event reuse', () {
    test(
        'RelayService.publishEvent automatically retries transient socket drop',
        () async {
      var connections = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final ws = await WebSocketTransformer.upgrade(req);
        connections++;
        if (connections == 1) {
          await ws.close();
          return;
        }
        ws.listen((raw) {
          final decoded = jsonDecode(raw as String) as List<dynamic>;
          if (decoded.isNotEmpty && decoded[0] == 'EVENT') {
            final ev = decoded[1] as Map<String, dynamic>;
            ws.add(jsonEncode(['OK', ev['id'], true, '']));
          }
        });
      });

      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = RelayService(preferences: prefs);
      final event = NostrEvent.sign(
        privateKeyHex: _senderSk,
        kind: 1,
        content: 'First-try publish over flaky circuit',
      );

      final relayUrl = 'ws://127.0.0.1:${server.port}';
      final result = await service.publishEvent(event, [relayUrl]);
      expect(result[relayUrl], 'ok');
      expect(connections, 2);
    });

    testWidgets(
        'NoteComposerPage clears spinner before dialog and retries without re-invoking Amber signer',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final mePub = _pubkeyOf(_senderSk);
      final identityService = _FakeIdentityService(
        identity: Identity(
          pubkey: mePub,
          npub: Nip19.npubFromHex(mePub),
          type: IdentityType.amber,
        ),
      );
      final relayService = _FakeRelayService(
        preferences: prefs,
        publishResponses: const [
          {'wss://relay.damus.io': 'timeout'},
          {'wss://relay.damus.io': 'ok'},
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: NoteComposerPage(
            identityService: identityService,
            relayService: relayService,
            relays: const ['wss://relay.damus.io'],
          ),
        ),
      );

      await tester.enterText(find.byType(TextField).first, 'Hello from Amber!');
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Publish'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Publish'));
      await tester.pumpAndSettle();

      expect(find.text('No relay accepted the note'), findsOneWidget);
      expect(find.text('Publishing…'), findsNothing);
      expect(identityService.signEventCalls, 1);

      await tester.tap(find.text('Retry publish'));
      await tester.pumpAndSettle();

      expect(identityService.signEventCalls, 1);
      expect(relayService.publishCalls, 2);
      expect(find.text('Published to 1 of 1 relays'), findsOneWidget);
    });
  });

  group('Bonus — NIP-89 Games Hub playable URL extraction & Connect4 state',
      () {
    test('extracts r/metadata links, strips <bech32>, and ignores source repos',
        () {
      final onosendai = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 31990,
        content: '{"name":"onosendai","website":"https://onosendai.tech"}',
        tags: const [
          ['d', '1700165345380'],
          ['r', 'https://github.com/arkin0x/ONOSENDAI', 'source'],
          ['r', 'https://onosendai.tech'],
        ],
      );
      expect(
        GameListing.fromEvent(onosendai)!.linkFor(TargetPlatform.android),
        'https://onosendai.tech',
      );

      final schess = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 31990,
        content:
            '{"name":"Schess Battle Royale","website":"https://schessgame.com/app.html"}',
        tags: const [
          ['d', 'ywt0twh8'],
          ['web', 'https://schessgame.com/app.html/n/<bech32>', 'nevent'],
        ],
      );
      expect(
        GameListing.fromEvent(schess)!.linkFor(TargetPlatform.android),
        'https://schessgame.com/app.html',
      );

      expect(
        sanitizePlayableGameUrl('https://wordsoul.ink/<bech32>'),
        'https://wordsoul.ink',
      );
    });

    testWidgets('GamesPage disables button with No web link for Connect4 stub',
        (tester) async {
      final connect4 = NostrEvent.sign(
        privateKeyHex: _friendSk,
        kind: 31990,
        content: '{"name":"Connect4"}',
        tags: const [
          ['d', 'connect4'],
          ['k', '30078'],
        ],
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final relayService = _FakeRelayService(
        preferences: prefs,
        queryHandler: (filter, relays) async => RelayQueryResult(
          events:
              filter['kinds']?.contains(31990) == true ? [connect4] : const [],
          respondingRelays: relays.length,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GamesPage(
              identityService: _FakeIdentityService(),
              relayService: relayService,
              relays: const ['wss://relay.damus.io'],
              preferences: prefs,
              loadImages: false,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Load games'));
      await tester.pumpAndSettle();

      expect(find.text('Connect4'), findsOneWidget);
      expect(find.text('No web link'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('No web link'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(button.onPressed, isNull);
    });
  });
}
