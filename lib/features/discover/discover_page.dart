import 'package:flutter/material.dart';

import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/relay_service.dart';
import '../../ui/render/note_card.dart';

/// Trending hashtags + hashtag explore, computed only from the user's
/// selected relays. No external trending service is contacted.
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.relayService,
    required this.relays,
    required this.loadImages,
  });

  final RelayService relayService;
  final List<String> relays;
  final bool loadImages;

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

    // Counts in batches, like Home.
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

    return ListView(
      padding: const EdgeInsets.all(16),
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
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: _explore,
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _searching ? null : () => _explore(_controller.text),
              child: const Text('Explore'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Text('Trending hashtags', style: theme.textTheme.titleMedium),
            const Spacer(),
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
          const Center(child: CircularProgressIndicator())
        else if (_trending.isEmpty)
          const Text('No hashtags observed on your relays yet.')
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final entry in _trending)
                ActionChip(
                  label: Text('#${entry.key} · ${entry.value}'),
                  onPressed: _searching ? null : () => _explore(entry.key),
                ),
            ],
          ),
        const SizedBox(height: 24),
        if (_activeTag != null) ...[
          Row(
            children: [
              Text('#$_activeTag', style: theme.textTheme.titleMedium),
              const SizedBox(width: 8),
              Text('${_results.length} notes',
                  style: theme.textTheme.bodySmall),
              const Spacer(),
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
          const SizedBox(height: 8),
          if (_searching)
            const Center(child: CircularProgressIndicator())
          else if (_results.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No notes with this hashtag on your relays.'),
            )
          else
            for (final note in _results)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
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
  }
}
