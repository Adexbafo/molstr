import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/feed_curation.dart';
import '../../core/nostr/interactions.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/user_relays.dart';
import '../../ui/render/article_card.dart';
import '../../ui/render/note_card.dart';
import '../../ui/render/poll_card.dart';
import '../../ui/theme/app_design_tokens.dart';

/// The Home feed: recent notes, polls, and articles from the selected relays,
/// with opt-in filters.
class HomeFeedPage extends StatefulWidget {
  const HomeFeedPage({
    super.key,
    required this.relays,
    required this.relayService,
    required this.onOpenRelaySettings,
    required this.loadImages,
    this.refreshToken = 0,
    this.viewerPubkey,
    this.onConnected,
  });

  final List<String> relays;
  final RelayService relayService;
  final VoidCallback onOpenRelaySettings;
  final bool loadImages;
  final int refreshToken;
  final String? viewerPubkey;
  final VoidCallback? onConnected;

  @override
  State<HomeFeedPage> createState() => _HomeFeedPageState();
}

class _HomeFeedPageState extends State<HomeFeedPage> {
  /// The relay layer accepts at most 60 ids per count request.
  static const _countBatchSize = 60;

  FeedResult? _result;
  bool _loading = false;
  String _status = '';
  int _lastRefreshToken = 0;
  bool _refreshPending = false;

  Map<String, NoteEngagement> _engagement = const {};
  int _engagementGeneration = 0;

  bool _hideReplies = true;
  bool _namedOnly = false;
  bool _hideRepeats = false;

  WebOfTrustSnapshot? _wotSnapshot;
  Set<String>? _trustedAuthors;
  bool _loadingTrust = false;
  int _trustGeneration = 0;

  @override
  void initState() {
    super.initState();
    _lastRefreshToken = widget.refreshToken;
    if (widget.refreshToken > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFeed();
      });
    }
  }

  @override
  void didUpdateWidget(covariant HomeFeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken == _lastRefreshToken) return;
    _lastRefreshToken = widget.refreshToken;
    if (_loading) {
      _refreshPending = true;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFeed();
      });
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  FeedResult _mergeFeedResults(FeedResult base, FeedResult extra) {
    final notesById = <String, NostrEvent>{
      for (final n in base.notes) n.id: n,
    };
    for (final n in extra.notes) {
      notesById.putIfAbsent(n.id, () => n);
    }

    final pollsById = <String, NostrEvent>{
      for (final p in base.polls) p.id: p,
    };
    for (final p in extra.polls) {
      pollsById.putIfAbsent(p.id, () => p);
    }

    final articlesByKey = <String, NostrEvent>{
      for (final a in base.articles) '${a.pubkey}|${a.dTag}': a,
    };
    for (final a in extra.articles) {
      final key = '${a.pubkey}|${a.dTag}';
      final existing = articlesByKey[key];
      if (existing == null || isPreferredReplaceableEvent(a, existing)) {
        articlesByKey[key] = a;
      }
    }

    final noteRelays = <String, Set<String>>{
      for (final e in base.noteRelays.entries) e.key: Set<String>.of(e.value),
    };
    extra.noteRelays.forEach((id, urls) {
      noteRelays.putIfAbsent(id, () => <String>{}).addAll(urls);
    });

    final profiles = <String, ProfileMetadata>{
      ...base.profiles,
      ...extra.profiles,
    };
    final connected = <String>{
      ...base.connectedRelays,
      ...extra.connectedRelays,
    }.toList();
    final failed = <String>{
      ...base.failedRelays.where((r) => !connected.contains(r)),
      ...extra.failedRelays.where((r) => !connected.contains(r)),
    }.toList();

    final notes = notesById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final polls = pollsById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final articles = articlesByKey.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return FeedResult(
      notes: notes,
      polls: polls,
      articles: articles,
      profiles: profiles,
      noteRelays: noteRelays,
      connectedRelays: connected,
      failedRelays: failed,
    );
  }

  Future<FeedResult> _fetchWotAuthorFeed(
    FeedResult current,
    WebOfTrustSnapshot snapshot, {
    bool Function()? isCurrent,
  }) async {
    bool currentRequest() => mounted && (isCurrent?.call() ?? true);
    if (!currentRequest()) return current;
    final authors = snapshot.prioritizedFeedAuthors(maxAuthors: 100);
    if (authors.isEmpty) return current;

    var merged = current;
    final primaryBatch = authors.take(50).toList();
    final secondaryBatch = authors.length > 50
        ? authors.skip(50).take(50).toList()
        : const <String>[];

    // Only two independent author batches, bounded as before. One failed
    // batch must not discard the other batch's successful response.
    Future<FeedResult?> fetchBatch(List<String> batch, int limit) async {
      try {
        return await widget.relayService.fetchFeed(
          widget.relays,
          limit: limit,
          authors: batch,
        );
      } catch (_) {
        return null;
      }
    }

    try {
      final results = await Future.wait<FeedResult?>([
        fetchBatch(primaryBatch, 50),
        if (secondaryBatch.isNotEmpty) fetchBatch(secondaryBatch, 40),
      ]);
      if (!currentRequest()) return current;
      for (final result in results) {
        if (result != null) merged = _mergeFeedResults(merged, result);
      }

      // If selected relays held zero notes from the user's trust graph, also
      // check configured global relays so Amber/outbox accounts still populate.
      final hasAnyTrustedItem = merged.notes.any(
            (n) => snapshot.trustedAuthors.contains(n.pubkey.toLowerCase()),
          ) ||
          merged.polls.any(
            (p) => snapshot.trustedAuthors.contains(p.pubkey.toLowerCase()),
          ) ||
          merged.articles.any(
            (a) => snapshot.trustedAuthors.contains(a.pubkey.toLowerCase()),
          );
      if (!hasAnyTrustedItem && currentRequest()) {
        if (!mounted) return current;
        final prefs = InteractionsScope.of(context)?.preferences;
        final globalRelays = prefs != null
            ? UserRelayService.loadGlobalRelaysFrom(prefs)
            : UserRelayService.defaultGlobalRelays;
        final extraRelays =
            globalRelays.where((r) => !widget.relays.contains(r)).toList();
        if (extraRelays.isNotEmpty) {
          final fallbackRes = await widget.relayService.fetchFeed(
            extraRelays,
            limit: 50,
            authors: primaryBatch,
          );
          merged = _mergeFeedResults(merged, fallbackRes);
        }
      }
    } catch (_) {
      // Keep base feed usable if targeted WoT fetch fails on a relay.
    }
    return merged;
  }

  Future<void> _loadFeed() async {
    if (widget.relays.isEmpty || _loading) return;
    widget.onConnected?.call();

    setState(() {
      _loading = true;
      // Results from an older count request must not update a new refresh.
      _engagementGeneration++;
      _status = 'Connecting to ${widget.relays.length} relay(s)…';
    });

    try {
      var result = await widget.relayService.fetchFeed(
        widget.relays,
        onStatus: (status) {
          if (mounted) setState(() => _status = status);
        },
      );
      if (!mounted) return;
      final activeWot = _wotSnapshot;
      if (_trustedAuthors != null && activeWot != null) {
        setState(() => _status = 'Loading notes from your Web of Trust…');
        result = await _fetchWotAuthorFeed(result, activeWot);
      }
      if (!mounted) return;
      // A temporary relay failure must not replace a readable feed with
      // the full-page connection error (or discard its scroll position).
      if (result.connectedRelays.isEmpty &&
          (_result?.connectedRelays.isNotEmpty ?? false)) {
        setState(() => _loading = false);
        _message('Refresh failed. Keeping the previously loaded feed.');
        return;
      }
      setState(() {
        _result = result;
        _loading = false;
      });
      unawaited(_loadEngagement(result));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message('Could not load the feed. Check your relays and try again.');
    } finally {
      if (mounted && _refreshPending) {
        _refreshPending = false;
        unawaited(_loadFeed());
      }
    }
  }

  /// Requests reply, like, repost, quote, and zap counts for every note and
  /// poll in [result]. Requests go in batches, so no item is left without one.
  Future<void> _loadEngagement(FeedResult result) async {
    final generation = ++_engagementGeneration;
    final ids = [
      for (final note in result.notes) note.id,
      for (final poll in result.polls) poll.id,
    ];
    if (ids.isEmpty || result.connectedRelays.isEmpty) return;

    for (var start = 0; start < ids.length; start += _countBatchSize) {
      final next = start + _countBatchSize;
      final end = next < ids.length ? next : ids.length;

      final counts = await widget.relayService.fetchNoteEngagement(
        ids.sublist(start, end),
        widget.relays,
      );
      if (!mounted || generation != _engagementGeneration) return;
      setState(() => _engagement = {..._engagement, ...counts});
    }
  }

  void _disableTrustFilter() {
    // Network requests may finish, but a cancelled toggle must never re-enable
    // the filter, replace the result, or clear a newer toggle's loading state.
    _trustGeneration++;
    setState(() {
      _trustedAuthors = null;
      _loadingTrust = false;
    });
  }

  Future<void> _enableTrustFilter() async {
    final viewer = widget.viewerPubkey?.toLowerCase();
    if (viewer == null || _loadingTrust) return;

    final interactions = InteractionsScope.of(context);
    final identity = interactions?.identityService;
    final identityGeneration = identity?.mutationGeneration;
    final generation = ++_trustGeneration;
    bool current() =>
        mounted &&
        generation == _trustGeneration &&
        widget.viewerPubkey?.toLowerCase() == viewer &&
        (identity == null ||
            (!identity.isMutatingCredentials &&
                identity.mutationGeneration == identityGeneration));

    if (!current()) return;

    // The shell already restores/updates the trust graph. Prefer its current
    // account snapshot; never borrow another account's graph. Reuse is display
    // only, not a claim that this graph has just been refreshed from relays.
    final scoped = interactions?.wotSnapshot;
    final cached = scoped?.viewerPubkey == viewer
        ? scoped
        : (_wotSnapshot?.viewerPubkey == viewer ? _wotSnapshot : null);
    setState(() {
      _loadingTrust = true;
      if (cached != null) {
        _wotSnapshot = cached;
        _trustedAuthors = cached.trustedAuthors;
      }
    });

    try {
      final snapshot = cached ??
          await loadWebOfTrustSnapshot(
            relayService: widget.relayService,
            viewer: viewer,
            relays: widget.relays,
            preferences: interactions?.preferences,
            includeDirectoryRelays: true,
          );
      if (!current()) return;
      if (snapshot == null) {
        _message(
          'No verified follow list was found on your relays. '
          'The Web of Trust filter stayed off.',
        );
        return;
      }
      if (cached == null) {
        setState(() {
          _wotSnapshot = snapshot;
          _trustedAuthors = snapshot.trustedAuthors;
        });
        interactions?.onWotUpdated?.call(snapshot);
      }
      final base = _result;
      if (base != null) {
        final updated = await _fetchWotAuthorFeed(
          base,
          snapshot,
          isCurrent: current,
        );
        if (!current()) return;
        setState(() {
          // A manual refresh may have completed while this request ran.
          // Preserve its results rather than restoring the older base feed.
          _result = identical(_result, base)
              ? updated
              : _mergeFeedResults(_result!, updated);
        });
        unawaited(_loadEngagement(_result!));
      }
    } catch (_) {
      if (current()) {
        _message(_trustedAuthors == null
            ? 'Could not load your Web of Trust. The filter stayed off.'
            : 'Could not update trusted-author notes. Keeping the current filter.');
      }
    } finally {
      if (current()) setState(() => _loadingTrust = false);
    }
  }

  bool _passesNameFilter(FeedResult result, String pubkey) {
    final lower = pubkey.toLowerCase();
    final muted = _wotSnapshot?.mutedAuthors ??
        InteractionsScope.of(context)?.wotSnapshot?.mutedAuthors;
    if (muted != null && muted.contains(lower)) return false;
    final hasProfile = result.profiles.containsKey(pubkey) ||
        result.profiles.containsKey(lower);
    if (_namedOnly && !hasProfile) return false;
    final trusted = _trustedAuthors;
    if (trusted != null && !trusted.contains(lower)) return false;
    return true;
  }

  Widget _connectPrompt(TextTheme textTheme) {
    final tokens = context.tokens;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: MolStrWidths.formMax),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
              24, 24, 24, AppSpacing.fabScrollClearance),
          shrinkWrap: true,
          children: [
            Text(
              'Connect MolStr to your relays',
              style: textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              'MolStr does not connect your Home feed automatically. Choose '
              'Connect & load recent notes to connect to your configured relays '
              'and load signature-verified notes. You choose when Home connects '
              'on each app launch. Other features may connect independently.',
              style: textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: widget.relays.isEmpty
                    ? const Text(
                        'No relays configured. Add at least one wss:// relay '
                        'in Settings.',
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Configured relays (${widget.relays.length})',
                            style: tabularStyle(textTheme.titleSmall),
                          ),
                          const SizedBox(height: 8),
                          for (final relay in widget.relays)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Text(
                                relay,
                                style: tokens.mono.copyWith(
                                  color:
                                      Theme.of(context).colorScheme.onSurface,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: widget.relays.isEmpty ? null : _loadFeed,
              icon: const Icon(Icons.sync),
              label: const Text('Connect & load recent notes'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: widget.onOpenRelaySettings,
              icon: const Icon(Icons.tune),
              label: const Text('Manage relays'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionFailed() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 56),
              const SizedBox(height: 12),
              const Text(
                'Could not connect to any configured relay. Check your internet '
                'connection or relay URLs.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loading ? null : _loadFeed,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: widget.onOpenRelaySettings,
                icon: const Icon(Icons.tune),
                label: const Text('Manage relays'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    if (_result == null && !_loading) {
      return _connectPrompt(textTheme);
    }

    if (_loading && (_result == null || _result!.connectedRelays.isEmpty)) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_status),
          ],
        ),
      );
    }

    final result = _result!;
    if (result.connectedRelays.isEmpty) {
      return _connectionFailed();
    }

    // Filters run before anything is built, so the status line can report
    // how many copies were hidden.
    final matchingNotes = [
      for (final note in result.notes)
        if (!(_hideReplies && note.isReply) &&
            _passesNameFilter(result, note.pubkey))
          note,
    ];
    final visibleNotes =
        _hideRepeats ? collapseRepeatedNotes(matchingNotes) : matchingNotes;
    final repeatsHidden = matchingNotes.length - visibleNotes.length;

    final feedItems = <(int, Widget)>[
      for (final note in visibleNotes)
        (
          note.createdAt,
          KeyedSubtree(
            key: ValueKey('note:${note.id}'),
            child: NoteCard(
              event: note,
              profile: result.profiles[note.pubkey],
              provenance: relayProvenance(result.noteRelays[note.id]),
              loadImages: widget.loadImages,
              engagement: _engagement[note.id],
            ),
          ),
        ),
    ];

    for (final event in result.polls) {
      final poll = PollData.fromEvent(event);
      if (poll == null || !_passesNameFilter(result, event.pubkey)) {
        continue;
      }
      feedItems.add((
        event.createdAt,
        KeyedSubtree(
          key: ValueKey('poll:${event.id}'),
          child: PollCard(
            poll: poll,
            profile: result.profiles[event.pubkey],
            provenance: relayProvenance(result.noteRelays[event.id]),
            loadImages: widget.loadImages,
            engagement: _engagement[event.id],
          ),
        ),
      ));
    }

    for (final event in result.articles) {
      final article = ArticleData.fromEvent(event);
      if (article == null || !_passesNameFilter(result, event.pubkey)) {
        continue;
      }
      feedItems.add((
        event.createdAt,
        KeyedSubtree(
          key: ValueKey('article:${event.id}'),
          child: ArticleCard(
            article: article,
            profile: result.profiles[event.pubkey],
            provenance: relayProvenance(result.noteRelays[event.id]),
            loadImages: widget.loadImages,
          ),
        ),
      ));
    }

    feedItems.sort((a, b) {
      final timeOrder = b.$1.compareTo(a.$1);
      if (timeOrder != 0) return timeOrder;
      // Relays can return same-second events in different orders.
      final aId = (a.$2.key! as ValueKey<String>).value;
      final bId = (b.$2.key! as ValueKey<String>).value;
      return aId.compareTo(bId);
    });

    final copyWord = repeatsHidden == 1 ? 'copy' : 'copies';
    final repeatNote =
        repeatsHidden == 0 ? '' : ' · $repeatsHidden repeated $copyWord hidden';
    final statusText =
        '${result.connectedRelays.length}/${widget.relays.length} relays '
        'connected · ${feedItems.length} items$repeatNote';

    final tokens = context.tokens;

    // Beta day-2 #4: one scrollable body — the filter chips scroll away
    // with the notes instead of eating vertical space above the list.
    // Bottom clearance prevents the floating compose button on compact phones
    // from overlapping the final card's action bar or text.
    return ListView(
      key: const PageStorageKey<String>('home-feed-scroll'),
      padding: const EdgeInsets.fromLTRB(
        16,
        12,
        16,
        AppSpacing.fabScrollClearance,
      ),
      children: [
        // Status + actions. On narrow phones the two text buttons squeeze
        // the status text into a ~9px column (one word per line, hundreds
        // of px tall) and push the notes below the fold, so the row stacks
        // vertically below ~480px instead.
        LayoutBuilder(
          builder: (context, constraints) {
            final Widget statusLine = Text(
              statusText,
              style: tabularStyle(
                textTheme.bodySmall?.copyWith(color: tokens.textMuted),
              ),
            );
            final List<Widget> actions = [
              TextButton.icon(
                onPressed: _loading ? null : _loadFeed,
                icon: _loading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 18),
                label: Text(_loading ? 'Refreshing…' : 'Refresh'),
              ),
              TextButton.icon(
                onPressed: widget.onOpenRelaySettings,
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Relays'),
              ),
            ];
            if (constraints.maxWidth >= 480) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: statusLine),
                  const SizedBox(width: 8),
                  ...actions,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                statusLine,
                const SizedBox(height: 4),
                Row(mainAxisSize: MainAxisSize.min, children: actions),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        // Compact chips so all four fit ~2 rows on a 340px phone instead of
        // stacking into four full-height rows (beta day-3 feedback).
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilterChip(
              label: const Text('Hide replies'),
              selected: _hideReplies,
              labelStyle: const TextStyle(fontSize: 13),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (selected) {
                setState(() => _hideReplies = selected);
              },
            ),
            FilterChip(
              label: const Text('Named authors only'),
              selected: _namedOnly,
              labelStyle: const TextStyle(fontSize: 13),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (selected) {
                setState(() => _namedOnly = selected);
              },
            ),
            Tooltip(
              message:
                  'Shows your posts, posts from people you follow, and posts '
                  'from people they follow. Reuses the loaded trust list when '
                  'available and fetches notes from a bounded author sample. '
                  'Tap again while loading to cancel the update.',
              child: FilterChip(
                label: Text(
                  _loadingTrust
                      ? (_trustedAuthors == null
                          ? 'Loading trust list…'
                          : 'Updating trust feed…')
                      : 'Web of Trust only',
                ),
                selected: _trustedAuthors != null,
                labelStyle: const TextStyle(fontSize: 13),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: widget.viewerPubkey == null
                    ? null
                    : (selected) {
                        if (_loadingTrust || !selected) {
                          _disableTrustFilter();
                        } else {
                          _enableTrustFilter();
                        }
                      },
              ),
            ),
            Tooltip(
              message: 'Keeps only the newest copy when the same author posts '
                  'identical text. Off by default, because someone posting '
                  '"gm" every day is not spam.',
              child: FilterChip(
                label: const Text('Hide repeated notes'),
                selected: _hideRepeats,
                labelStyle: const TextStyle(fontSize: 13),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: (selected) {
                  setState(() => _hideRepeats = selected);
                },
              ),
            ),
          ],
        ),
        const Divider(height: 20),
        if (feedItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
            child: Center(
              child: Text(
                _trustedAuthors != null &&
                        (_wotSnapshot?.directFollows.isEmpty ?? false)
                    ? 'Your follow list has no accounts yet. Follow people to '
                        'populate your Web of Trust feed.'
                    : 'No matching notes returned from these relays.',
                textAlign: TextAlign.center,
              ),
            ),
          )
        else ...[
          for (final item in feedItems)
            Padding(
              // The key must be on the direct sliver child, not only on
              // its nested card, to retain element state across reordering.
              key: item.$2.key,
              padding: const EdgeInsets.only(bottom: 10),
              child: item.$2,
            ),
        ],
      ],
    );
  }
}
