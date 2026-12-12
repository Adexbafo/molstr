import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/nostr/game_listing.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';

/// Built-in discovery relays for the NIP-89 games hub.
///
/// The games hub queries your own relays plus this fixed list, because a
/// brand-new relay list almost never carries kind-31990 game handlers yet.
/// The list is hardcoded and documented (nothing is fetched dynamically), and
/// users extend coverage by adding relays in Settings, in line with MolStr's
/// user-controlled-relay privacy stance.
class GameDiscovery {
  GameDiscovery._();

  /// Discovery relays probed 2026-12-02: relay.damus.io refuses WebSocket
  /// upgrades (HTTP 503) and relay.nostr.band times out for anonymous
  /// clients — both were silently returning nothing (beta finding #9: games
  /// stopped loading; the code is fine, the data set rotted). nostr.wine and
  /// relay.mostr.pub are verified alive and carry the most NIP-89 handler
  /// traffic. Re-probed 2026-12-04 (day-3 beta #5): all four still answer
  /// and together carry 700+ kind-31990 handlers, none tagged #d=game /
  /// #t=game — the hub therefore loads the full handler directory.
  static const relays = <String>[
    'wss://nos.lol',
    'wss://relay.primal.net',
    'wss://nostr.wine',
    'wss://relay.mostr.pub',
  ];

  /// Well-known game handler identifiers the hub also queries directly
  /// (day-3 beta #5). A network-wide probe on 2026-12-04 found no handlers
  /// tagged #d=game or #t=game yet — the convention is too new — so games
  /// published under these classic identifiers still surface as soon as
  /// they exist on any connected relay.
  static const knownGameDValues = <String>[
    'game',
    'chess',
    'tictactoe',
    'wordle',
    'quiz',
    'trivia',
  ];

  /// Queries that find game listings: MolStr-tagged announcements plus
  /// standard NIP-89 game handlers (d=game). Handlers that carry only a
  /// d tag and no t tag were previously invisible — the reported "some
  /// games load, others do not" bug.
  static List<Map<String, dynamic>> get listingFilters => const [
        {
          'kinds': [31990],
          '#t': ['nostr-game'],
          'limit': 100,
        },
        {
          'kinds': [31990],
          '#t': ['game'],
          'limit': 100,
        },
        {
          'kinds': [31990],
          '#d': ['game'],
          'limit': 200,
        },
        {
          // Day-3 beta #5: query well-known game handler identifiers so
          // games surface even before a #d=game/#t=game convention takes
          // hold network-wide.
          'kinds': [31990],
          '#d': knownGameDValues,
          'limit': 200,
        },
      ];

  /// User relays first (privacy: prefer what the user chose), then discovery
  /// relays, deduplicated, order preserved.
  static List<String> mergedRelays(List<String> userRelays) {
    final merged = <String>[];
    for (final relay in [...userRelays, ...relays]) {
      if (!merged.contains(relay)) merged.add(relay);
    }
    return merged;
  }
}

class GameEngagement {
  const GameEngagement({
    this.mentions = 0,
    this.ratingCount = 0,
    this.ratingSum = 0,
  });

  final int mentions;
  final int ratingCount;
  final int ratingSum;

  double get average => ratingCount == 0 ? 0 : ratingSum / ratingCount;
}

class GamesLoadResult {
  const GamesLoadResult({
    required this.all,
    required this.friendGames,
  });

  final List<GameListing> all;
  final List<GameListing> friendGames;
}

int parseStarRating(String content) {
  final stars = content.split('⭐').length - 1 + content.split('★').length - 1;
  if (stars > 0) return stars > 5 ? 5 : stars;

  final match = RegExp(r'(\d)\s*/\s*5').firstMatch(content);
  if (match != null) {
    final value = int.tryParse(match.group(1) ?? '');
    if (value != null && value > 0 && value <= 5) return value;
  }

  return 0;
}

class GameService {
  GameService({
    required this.relayService,
    required this.preferences,
  });

  final RelayService relayService;
  final SharedPreferences preferences;

  static const _manualKey = 'molstr.games.manual';
  static const _featuredKey = 'molstr.games.featured';

  List<GameListing> loadManualGames() {
    final raw = preferences.getStringList(_manualKey) ?? const [];
    final games = <GameListing>[];
    for (final item in raw) {
      try {
        final decoded = jsonDecode(item);
        if (decoded is Map<String, dynamic>) {
          final game = GameListing.fromJson(decoded);
          if (game != null) games.add(game);
        }
      } catch (_) {}
    }
    return games;
  }

  Future<void> addManualGame(GameListing game) async {
    final games = loadManualGames()
        .where((item) => item.address != game.address)
        .toList()
      ..add(game);

    await preferences.setStringList(
      _manualKey,
      games.map((item) => jsonEncode(item.toJson())).toList(),
    );
  }

  String? getFeaturedGameAddress() => preferences.getString(_featuredKey);

  Future<void> setFeaturedGame(String address) async {
    await preferences.setString(_featuredKey, address);
  }

  Future<GamesLoadResult> loadGames({required String? viewerPubkey}) async {
    final byAddress = <String, GameListing>{};
    final bestEventByAddress = <String, NostrEvent>{};
    final friendAddresses = <String>{};
    final targetRelays = GameDiscovery.mergedRelays(relayService.loadRelays());

    var follows = <String>[];
    if (viewerPubkey != null) {
      follows = <String>{
        ...?preferences.getStringList('molstr.follows.v2.$viewerPubkey'),
        ...?preferences.getStringList('molstr.follows.$viewerPubkey'),
      }.take(80).toList();
    }
    final followSet = follows.map((p) => p.toLowerCase()).toSet();

    final combinedFilters = <Map<String, dynamic>>[
      ...GameDiscovery.listingFilters,
      if (follows.isNotEmpty)
        <String, dynamic>{
          'kinds': [31990],
          'authors': follows,
          'limit': 100,
        },
    ];

    final query = await relayService.queryEventsMulti(
      combinedFilters,
      targetRelays,
    );
    for (final event in query.events) {
      final game = GameListing.fromEvent(event);
      if (game == null) continue;
      final existingEvent = bestEventByAddress[game.address];
      if (existingEvent == null ||
          isPreferredReplaceableEvent(event, existingEvent)) {
        bestEventByAddress[game.address] = event;
        byAddress[game.address] = game;
      }
      if (followSet.contains(game.developerPubkey.toLowerCase())) {
        friendAddresses.add(game.address);
      }
    }

    for (final game in loadManualGames()) {
      byAddress.putIfAbsent(game.address, () => game);
    }

    final all = byAddress.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final friendGames =
        all.where((game) => friendAddresses.contains(game.address)).toList();

    return GamesLoadResult(all: all, friendGames: friendGames);
  }

  Future<Map<String, GameEngagement>> loadEngagement(
    List<GameListing> games,
  ) async {
    final tags = games.map((game) => game.d).toSet().toList();
    if (tags.isEmpty) return const {};

    final query = await relayService.queryEvents(
      {
        'kinds': [1],
        '#t': tags,
        'limit': 200,
      },
      GameDiscovery.mergedRelays(relayService.loadRelays()),
    );

    final result = <String, GameEngagement>{
      for (final game in games) game.d: const GameEngagement(),
    };

    for (final event in query.events) {
      final noteTags = event.tags
          .where((tag) => tag.length >= 2 && tag[0] == 't')
          .map((tag) => tag[1].toLowerCase())
          .toSet();

      final stars = parseStarRating(event.content);

      for (final game in games) {
        if (!noteTags.contains(game.d.toLowerCase())) continue;

        final current = result[game.d]!;
        result[game.d] = GameEngagement(
          mentions: current.mentions + 1,
          ratingCount: current.ratingCount + (stars > 0 ? 1 : 0),
          ratingSum: current.ratingSum + stars,
        );
      }
    }

    return result;
  }

  Future<List<NostrEvent>> loadCommunity(String gameTag) async {
    final query = await relayService.queryEvents(
      {
        'kinds': [1],
        '#t': [gameTag],
        'limit': 100,
      },
      GameDiscovery.mergedRelays(relayService.loadRelays()),
    );

    final events = query.events.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return events;
  }
}
