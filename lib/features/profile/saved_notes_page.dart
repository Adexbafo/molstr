import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/engagement_observations.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/nostr_lists.dart';
import '../../ui/render/note_card.dart';
import '../../ui/theme/app_design_tokens.dart';

/// Your bookmarks (private) and pinned notes (public), read from relays.
class SavedNotesPage extends StatefulWidget {
  const SavedNotesPage({
    super.key,
    required this.interactions,
    required this.loadImages,
  });

  final Interactions interactions;
  final bool loadImages;

  @override
  State<SavedNotesPage> createState() => _SavedNotesPageState();
}

class _SavedNotesPageState extends State<SavedNotesPage> {
  late final NostrListService _lists;

  List<NostrEvent> _bookmarks = const [];
  List<NostrEvent> _pinned = const [];
  Map<String, ProfileMetadata> _profiles = const {};
  Map<String, NoteEngagement> _engagement = const {};
  int _loadGeneration = 0;
  int _countGeneration = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _lists = NostrListService(
      identityService: widget.interactions.identityService,
      relayService: widget.interactions.relayService,
      preferences: widget.interactions.preferences,
    );
    _load();
  }

  bool _current(int generation, EngagementScope? scope) {
    if (!mounted || generation != _loadGeneration) return false;
    if (widget.interactions.isEngagementScopeCurrent(scope)) return true;
    // Do not leave another account's saved content visible, or an endless
    // spinner, after rejecting an in-flight account/routing completion.
    setState(() {
      _bookmarks = const [];
      _pinned = const [];
      _profiles = const {};
      _engagement = const {};
      _loading = false;
      _error =
          'Account or routing changed. Reopen Saved to load the current lists.';
    });
    return false;
  }

  Future<void> _loadCounts(
      Iterable<String> targets, int generation, EngagementScope? scope) async {
    final countGeneration = ++_countGeneration;
    final ids = targets.toSet().take(100).toList();
    bool current() =>
        _current(generation, scope) && countGeneration == _countGeneration;
    for (var start = 0; start < ids.length; start += 60) {
      final end = start + 60 < ids.length ? start + 60 : ids.length;
      void accept(Map<String, NoteEngagement> counts) {
        if (!current()) return;
        setState(() => _engagement = {..._engagement, ...counts});
      }

      try {
        if (!current()) return;
        final counts =
            await widget.interactions.relayService.fetchNoteEngagement(
          ids.sublist(start, end),
          widget.interactions.relays,
          onPartial: accept,
        );
        accept(counts);
      } catch (_) {
        // Unavailable is not zero. Leave cards and previous observations intact.
      }
    }
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    ++_countGeneration;
    final scope = widget.interactions.engagementScope;
    setState(() {
      _loading = true;
      _error = null;
    });

    final relays = widget.interactions.relays;
    final relayService = widget.interactions.relayService;

    try {
      final bookmarkIds =
          await _lists.sync(kind: kBookmarkListKind, relays: relays);
      if (!_current(generation, scope)) return;
      final pinIds = await _lists.sync(kind: kPinListKind, relays: relays);
      if (!_current(generation, scope)) return;

      if (bookmarkIds == null && pinIds == null) {
        if (!_current(generation, scope)) return;
        setState(() {
          _loading = false;
          _error = 'Could not read your lists from your relays. Try again.';
        });
        return;
      }

      final ids = <String>{...?bookmarkIds, ...?pinIds};
      var events = <NostrEvent>[];
      if (ids.isNotEmpty) {
        final query = await relayService.queryEvents(
          {'ids': ids.take(100).toList()},
          relays,
        );
        if (!_current(generation, scope)) return;
        events = query.events.where((event) => ids.contains(event.id)).toList();
      }

      final profiles = <String, ProfileMetadata>{};
      final authors = events.map((e) => e.pubkey).toSet().take(50).toList();
      if (authors.isNotEmpty) {
        final meta = await relayService.queryEvents(
          {
            'kinds': [0],
            'authors': authors,
          },
          relays,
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

      List<NostrEvent> pick(Set<String>? wanted) => events
          .where((e) => wanted?.contains(e.id.toLowerCase()) ?? false)
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

      if (!_current(generation, scope)) return;
      setState(() {
        _bookmarks = pick(bookmarkIds);
        _pinned = pick(pinIds);
        _profiles = profiles;
        _loading = false;
      });
      unawaited(
          _loadCounts(events.map((event) => event.id), generation, scope));
    } catch (_) {
      if (!_current(generation, scope)) return;
      setState(() {
        _loading = false;
        _error = 'Could not load saved notes.';
      });
    }
  }

  Widget _list(List<NostrEvent> notes, String emptyText) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    if (notes.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(emptyText, textAlign: TextAlign.center),
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: MolStrWidths.feedMax),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          itemCount: notes.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final note = notes[index];
            return NoteCard(
              key: ValueKey('saved:${note.id}'),
              event: note,
              profile: _profiles[note.pubkey],
              provenance: '',
              loadImages: widget.loadImages,
              engagement: _engagement[note.id],
              onInteractionPublished: () => unawaited(_loadCounts(
                  [..._bookmarks, ..._pinned].map((event) => event.id),
                  _loadGeneration,
                  widget.interactions.engagementScope)),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Saved'),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(
                icon: const Icon(Icons.bookmark_outline),
                text: 'Bookmarks (${_bookmarks.length})',
              ),
              Tab(
                icon: const Icon(Icons.push_pin_outlined),
                text: 'Pinned (${_pinned.length})',
              ),
            ],
          ),
        ),
        body: InteractionsScope(
          interactions: widget.interactions,
          child: TabBarView(
            children: [
              _list(
                _bookmarks,
                'No bookmarks yet. Tap 🔖 on any note. Only you can see them.',
              ),
              _list(
                _pinned,
                'No pinned notes yet. Tap 📌 on one of your own notes.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
