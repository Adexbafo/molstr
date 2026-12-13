import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/nostr/feed_curation.dart';
import '../../core/nostr/interactions.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/relay_service.dart';
import '../../ui/render/note_card.dart';
import '../../ui/theme/app_design_tokens.dart';

/// Common Nostr-ecosystem hashtags offered as one-tap starting points.
/// Deliberately curated (beta finding #11) so the default view surfaces
/// community staples instead of whatever spam tags happen to be loudest.
const _curatedHashtags = [
  'nostr',
  'bitcoin',
  'grownostr',
  'plebchain',
  'bitcoiner',
  'amethyst',
  'molstr',
  'biblestr',
  'artstr',
  'photograstr',
  'foodstr',
  'musicstr',
];

/// Trending hashtags + hashtag explore, computed only from the user's
/// selected relays. No external trending service is contacted.
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.relayService,
    required this.relays,
    required this.loadImages,
    this.viewerPubkey,
  });

  final RelayService relayService;
  final List<String> relays;
  final bool loadImages;
  final String? viewerPubkey;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  /// The relay layer accepts at most 60 ids per count request.
  static const _countBatchSize = 60;

  final _controller = TextEditingController();

  List<MapEntry<String, int>> _trending = const [];
  bool _trendingLoading = false;
  bool _trendingLoaded = false;
  String? _trendingError;

  String? _activeTag;
  List<NostrEvent> _results = const [];
  Map<String, ProfileMetadata> _profiles = const {};
  Map<String, NoteEngagement> _engagement = const {};
  bool _searching = false;
  int _generation = 0;

  bool _hideNoProfile = true;
  bool _hideRepeated = true;
  Set<String>? _trustedAuthors;
  bool _loadingTrust = false;
  bool _trustFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadTrending();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _passesFilters(NostrEvent note) {
    final lower = note.pubkey.toLowerCase();
    final muted = InteractionsScope.of(context)?.wotSnapshot?.mutedAuthors;
    if (muted != null && muted.contains(lower)) return false;
    if (_trustedAuthors?.contains(lower) ?? false) return true;
    final signals = spamSignalsFor(
      note: note,
      result: FeedResult(
        notes: _results,
        profiles: _profiles,
        noteRelays: const {},
        connectedRelays: const [],
        failedRelays: const [],
      ),
      trustedAuthors: _trustedAuthors,
    );
    return !matchesSpamRules(
      signals: signals,
      hideNoProfile: _hideNoProfile,
      hideLowSocial: _hideRepeated,
      minRepeats: 2,
    );
  }

  Future<void> _loadTrending() async {
    if (widget.relays.isEmpty) {
      setState(() {
        _trendingError = 'No relays are configured. Add one in Settings.';
        _trendingLoaded = true;
      });
      return;
    }

    setState(() {
      _trendingLoading = true;
      _trendingError = null;
    });

    final query = await widget.relayService.queryEvents(
      {
        'kinds': [1],
        'limit': 200
      },
      widget.relays,
    );

    final counts = <String, int>{};
    for (final event in query.events) {
      for (final tag in event.tags) {
        if (tag.length < 2 || tag[0] != 't') continue;
        final value = tag[1].trim().toLowerCase();
        if (value.isEmpty || value.length > 30) continue;
        counts[value] = (counts[value] ?? 0) + 1;
      }
    }

    final top = counts.entries.toList()
      ..sort((a, b) => b.value != a.value
          ? b.value.compareTo(a.value)
          : a.key.compareTo(b.key));

    if (!mounted) return;
    setState(() {
      _trending = top.take(12).toList();
      _trendingLoading = false;
      _trendingLoaded = true;
      if (!query.reachedRelay) {
        _trendingError = 'No relay responded.';
      }
    });
  }

  Future<void> _loadTrust() async {
    if (_trustedAuthors != null || _loadingTrust) return;
    setState(() => _loadingTrust = true);
    try {
      final viewer = widget.viewerPubkey;
      if (viewer == null) {
        setState(() {
          _trustFailed = true;
        });
        return;
      }
      final interactions = InteractionsScope.of(context);
      final snapshot = await loadWebOfTrustSnapshot(
        relayService: widget.relayService,
        viewer: viewer,
        relays: widget.relays,
        preferences: interactions?.preferences,
        includeDirectoryRelays: true,
      );
      if (!mounted) return;
      if (snapshot == null) {
        setState(() {
          _trustFailed = true;
          _trustedAuthors = null;
        });
      } else {
        interactions?.onWotUpdated?.call(snapshot);
        setState(() => _trustedAuthors = snapshot.trustedAuthors);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _trustFailed = true;
        _trustedAuthors = null;
      });
    } finally {
      if (mounted) setState(() => _loadingTrust = false);
    }
  }

  Future<void> _explore(String rawTag) async {
    final tag = rawTag.trim().replaceFirst('#', '').toLowerCase();
    if (tag.isEmpty || widget.relays.isEmpty) return;

    final generation = ++_generation;
    setState(() {
      _activeTag = tag;
      _searching = true;
      _results = const [];
      _profiles = const {};
      _engagement = const {};
    });

    final query = await widget.relayService.queryEvents(
      {
        'kinds': [1],
        '#t': [tag],
        'limit': 50
      },
      widget.relays,
    );
    if (!mounted || generation != _generation) return;

    final byId = <String, NostrEvent>{};
    for (final event in query.events) {
      byId.putIfAbsent(event.id, () => event);
    }
    final notes = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final profiles = <String, ProfileMetadata>{};
    final authors = notes.map((e) => e.pubkey).toSet().take(50).toList();
    if (authors.isNotEmpty) {
      final meta = await widget.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': authors
        },
        widget.relays,
      );
      for (final event in meta.events) {
        final profile = ProfileMetadata.fromKind0(event);
        if (profile == null) continue;
        final existing = profiles[profile.pubkey];
        if (existing == null || profile.createdAt > existing.createdAt) {
          profiles[profile.pubkey] = profile;
        }
      }
    }

    if (!mounted || generation != _generation) return;
    setState(() {
      _results = notes;
      _profiles = profiles;
      _searching = false;
    });

    final ids = notes.map((n) => n.id).toList();
    for (var start = 0; start < ids.length; start += _countBatchSize) {
      final next = start + _countBatchSize;
      final end = next < ids.length ? next : ids.length;
      final counts = await widget.relayService.fetchNoteEngagement(
        ids.sublist(start, end),
        widget.relays,
      );
      if (!mounted || generation != _generation) return;
      setState(() => _engagement = {..._engagement, ...counts});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final visible = _results.where(_passesFilters).toList();
    final filteredOut = _results.length - visible.length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxChipLabelWidth =
            math.min(200.0, math.max(110.0, constraints.maxWidth - 72));

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Explore a hashtag',
                      hintText: '#molstr',
                      isDense: true,
                    ),
                    onSubmitted: _explore,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed:
                      _searching ? null : () => _explore(_controller.text),
                  child: const Text('Explore'),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text('Popular on Nostr', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            Wrap(
              spacing: 4,
              runSpacing: 0,
              children: [
                for (final tag in _curatedHashtags)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    label: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxChipLabelWidth),
                      child: Text(
                        '#$tag',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onPressed: _searching ? null : () => _explore(tag),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Trending hashtags',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh trending',
                  onPressed: _trendingLoading ? null : _loadTrending,
                  icon: _trendingLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_trendingError != null)
              Text(_trendingError!,
                  style: TextStyle(color: theme.colorScheme.error))
            else if (_trendingLoading && !_trendingLoaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_trending.isEmpty)
              Text(
                'No hashtags observed on your relays yet.',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: tokens.textMuted),
              )
            else
              Wrap(
                spacing: 4,
                runSpacing: 0,
                children: [
                  for (final entry in _trending.take(8))
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: ConstrainedBox(
                        constraints:
                            BoxConstraints(maxWidth: maxChipLabelWidth),
                        child: Text(
                          '#${entry.key} · ${entry.value}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tabularStyle(theme.textTheme.labelMedium),
                        ),
                      ),
                      onPressed: _searching ? null : () => _explore(entry.key),
                    ),
                ],
              ),
            const SizedBox(height: 24),
            if (_activeTag != null) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ConstrainedBox(
                          constraints:
                              BoxConstraints(maxWidth: maxChipLabelWidth),
                          child: Text(
                            '#$_activeTag',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        Text(
                          '${visible.length} notes'
                          '${filteredOut > 0 ? ' · $filteredOut filtered' : ''}',
                          style: tabularStyle(
                            theme.textTheme.bodySmall?.copyWith(
                              color: tokens.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => setState(() {
                      _activeTag = null;
                      _results = const [];
                      _engagement = const {};
                    }),
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 4,
                runSpacing: 0,
                children: [
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    label: const Text('Hide no-profile accounts'),
                    selected: _hideNoProfile,
                    onSelected: (value) =>
                        setState(() => _hideNoProfile = value),
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    label: const Text('Hide repeated posts'),
                    selected: _hideRepeated,
                    onSelected: (value) =>
                        setState(() => _hideRepeated = value),
                  ),
                  Tooltip(
                    message: _trustFailed
                        ? 'Trust list unavailable — enable Web of Trust on Home once, then return here.'
                        : 'Never hides accounts inside your Web of Trust',
                    child: FilterChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(_loadingTrust
                          ? 'Loading trust…'
                          : 'Trusted authors only'),
                      selected: _trustedAuthors != null,
                      onSelected: _loadingTrust
                          ? null
                          : (value) {
                              if (value) {
                                _loadTrust();
                              } else {
                                setState(() {
                                  _trustedAuthors = null;
                                  _trustFailed = false;
                                });
                              }
                            },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    filteredOut == _results.length && _results.isNotEmpty
                        ? 'All notes were filtered out. Loosen the filters above.'
                        : 'No notes with this hashtag on your relays.',
                  ),
                )
              else
                for (final note in visible)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: NoteCard(
                      key: ValueKey('discover:${note.id}'),
                      event: note,
                      profile: _profiles[note.pubkey],
                      provenance: '',
                      loadImages: widget.loadImages,
                      engagement: _engagement[note.id],
                    ),
                  ),
            ],
          ],
        );
      },
    );
  }
}
