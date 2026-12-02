import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/interactions.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/pinned_notes.dart';
import '../../core/nostr/relay_service.dart';
import '../../ui/render/note_card.dart';
import '../../ui/render/poll_card.dart';
import '../../ui/widgets/account_switcher_sheet.dart';
import '../../ui/widgets/molstr_avatar.dart';
import '../../ui/widgets/nip05_badge.dart';
import '../../ui/widgets/social_counts_line.dart';
import 'profile_editor_page.dart';
import 'saved_notes_page.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.identity,
    required this.relayService,
    required this.relays,
    required this.loadImages,
    required this.identityService,
    required this.onRemoveIdentity,
    required this.onAccountsChanged,
  });

  final Identity identity;
  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final bool loadImages;
  final VoidCallback onRemoveIdentity;
  final VoidCallback onAccountsChanged;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage>
    with SingleTickerProviderStateMixin {
  /// The relay layer accepts at most 60 ids per count request.
  static const _countBatchSize = 60;

  late final TabController _tabs;
  FeedResult? _result;
  List<NostrEvent> _pinned = const [];
  Map<String, NoteEngagement> _engagement = const {};
  int _engagementGeneration = 0;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await widget.relayService.fetchFeed(
        widget.relays,
        limit: 50,
        authors: [widget.identity.pubkey],
      );

      // A failed pin lookup must not break the profile. Null keeps whatever
      // pins were last seen.
      List<NostrEvent>? pins;
      try {
        pins = await fetchPinnedNotes(
          relayService: widget.relayService,
          pubkey: widget.identity.pubkey,
          relays: widget.relays,
        );
      } catch (_) {
        pins = null;
      }

      if (!mounted) return;

      setState(() {
        _result = result;
        _pinned = pins ?? _pinned;
        _engagement = const {};
        _loading = false;
      });

      unawaited(_loadEngagement(result));
    } catch (_) {
      if (!mounted) return;

      setState(() {
        _loading = false;
        _error = 'Could not load your profile from your relays.';
      });
    }
  }

  Future<void> _loadEngagement(FeedResult result) async {
    final generation = ++_engagementGeneration;

    // Pinned notes go first so they are always counted.
    final ids = <String>{
      for (final event in _pinned) event.id,
      for (final poll in result.polls) poll.id,
      for (final note in result.notes) note.id,
    }.toList();

    if (ids.isEmpty || result.connectedRelays.isEmpty) return;

    try {
      for (var start = 0; start < ids.length; start += _countBatchSize) {
        final next = start + _countBatchSize;
        final end = next < ids.length ? next : ids.length;

        // Ask every selected relay, not only those that answered this load.
        final counts = await widget.relayService.fetchNoteEngagement(
          ids.sublist(start, end),
          widget.relays,
        );

        if (!mounted || generation != _engagementGeneration) return;
        setState(() => _engagement = {..._engagement, ...counts});
      }
    } catch (_) {
      if (!mounted || generation != _engagementGeneration) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Interaction counts could not be refreshed. Try refreshing again.',
          ),
        ),
      );
    }
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(label)));
  }

  /// A note or poll as a card. Pins can be either.
  Widget _card(NostrEvent event, FeedResult result) {
    if (event.kind == 1068) {
      final poll = PollData.fromEvent(event);
      if (poll != null) {
        return PollCard(
          key: ValueKey('poll:${event.id}'),
          poll: poll,
          profile: result.profiles[event.pubkey],
          provenance: relayProvenance(result.noteRelays[event.id]),
          loadImages: widget.loadImages,
          engagement: _engagement[event.id],
        );
      }
    }
    return NoteCard(
      key: ValueKey('note:${event.id}'),
      event: event,
      profile: result.profiles[event.pubkey],
      provenance: relayProvenance(result.noteRelays[event.id]),
      loadImages: widget.loadImages,
      engagement: _engagement[event.id],
    );
  }

  List<Widget> _emptyNotes() {
    return const [
      Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'No notes from this identity were found on your relays yet.',
          ),
        ),
      ),
    ];
  }

  List<Widget> _notesTab(List<NostrEvent> notes) {
    if (notes.isEmpty) return _emptyNotes();
    final result = _result!;
    return [for (final note in notes) _card(note, result)];
  }

  /// The Notes tab: a Pinned section first, then the rest.
  List<Widget> _notesWithPins(List<NostrEvent> notes) {
    if (_pinned.isEmpty) return _notesTab(notes);
    if (notes.isEmpty && _pinned.isEmpty) return _emptyNotes();

    final result = _result!;
    final theme = Theme.of(context);

    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            const Icon(Icons.push_pin, size: 16),
            const SizedBox(width: 6),
            Text('Pinned', style: theme.textTheme.titleSmall),
          ],
        ),
      ),
      for (final event in _pinned) _card(event, result),
      if (notes.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 8),
          child: Text('Notes', style: theme.textTheme.titleSmall),
        ),
      for (final note in notes) _card(note, result),
    ];
  }

  List<Widget> _pollCards() {
    final result = _result;
    if (result == null) return const [];
    final parsed =
        result.polls.map(PollData.fromEvent).whereType<PollData>().toList();
    if (parsed.isEmpty) {
      return const [
        Center(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Text('No polls found on your relays yet.'),
          ),
        ),
      ];
    }
    return [
      for (final poll in parsed)
        PollCard(
          key: ValueKey(poll.event.id),
          poll: poll,
          profile: result.profiles[poll.event.pubkey],
          provenance: relayProvenance(result.noteRelays[poll.event.id]),
          loadImages: widget.loadImages,
          engagement: _engagement[poll.event.id],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final profile = _result?.profiles[widget.identity.pubkey];
    final lud16 = profile?.lud16;
    final moneroAddress = profile?.moneroAddress;
    final name = profile?.bestName ?? shortNpub(widget.identity.npub);
    final picture = profile?.picture;
    final banner = profile?.banner;

    if (_loading && _result == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _result == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 56),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final allNotes = _result?.notes ?? const <NostrEvent>[];
    final pinnedIds = {for (final event in _pinned) event.id};

    // Pinned notes move to their own section instead of appearing twice.
    final notes = [
      for (final note in allNotes)
        if (!note.isReply && !pinnedIds.contains(note.id)) note,
    ];
    final replies = [
      for (final note in allNotes)
        if (note.isReply) note,
    ];
    final pollCount = (_result?.polls ?? const <NostrEvent>[]).length;
    final hasBanner =
        banner != null && widget.loadImages && banner.startsWith('https://');

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          children: [
            SizedBox(
              height: hasBanner ? 84 : 60,
              width: double.infinity,
              child: hasBanner
                  ? Image.network(
                      banner,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _bannerGradient(),
                    )
                  : _bannerGradient(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MolStrAvatar(
                    name: name,
                    picture: picture,
                    loadImages: widget.loadImages,
                    radius: 34,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        InkWell(
                          onTap: () =>
                              _copy(widget.identity.npub, 'npub copied.'),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                shortNpub(widget.identity.npub),
                                style: textTheme.bodySmall,
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.copy,
                                size: 12,
                                color: textTheme.bodySmall?.color,
                              ),
                            ],
                          ),
                        ),
                        if (profile?.nip05 != null) ...[
                          const SizedBox(height: 4),
                          Nip05Badge(
                            identifier: profile!.nip05!,
                            pubkey: widget.identity.pubkey,
                          ),
                        ],
                        const SizedBox(height: 6),
                        SocialCountsLine(
                          pubkey: widget.identity.pubkey,
                          relayService: widget.relayService,
                          relays: widget.relays,
                        ),
                        if (profile?.about != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            profile!.about!,
                            style: textTheme.bodySmall,
                          ),
                        ],
                        if (lud16 != null) ...[
                          const SizedBox(height: 8),
                          InkWell(
                            onTap: () =>
                                _copy(lud16, 'Lightning address copied.'),
                            child: Row(
                              children: [
                                const Icon(Icons.bolt, size: 16),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    lud16,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (moneroAddress != null) ...[
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: () =>
                                _copy(moneroAddress, 'Monero address copied.'),
                            child: Row(
                              children: [
                                const Icon(Icons.lock_outline, size: 16),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    moneroAddress,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    onPressed: _loading ? null : _load,
                    icon: _loading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Primary actions (beta redesign #3): what you do often.
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () async {
                            final saved =
                                await Navigator.of(context).push<bool>(
                              MaterialPageRoute<bool>(
                                builder: (_) => ProfileEditorPage(
                                  identityService: widget.identityService,
                                  relayService: widget.relayService,
                                  relays: widget.relays,
                                  current: profile,
                                  loadImages: widget.loadImages,
                                ),
                              ),
                            );
                            if (saved == true) _load();
                          },
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Edit profile'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            final interactions = InteractionsScope.of(context);
                            if (interactions == null) return;
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => SavedNotesPage(
                                  interactions: interactions,
                                  loadImages: widget.loadImages,
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.bookmarks_outlined),
                          label: const Text('Saved'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => showAccountSwitcherSheet(
                            context: context,
                            identityService: widget.identityService,
                            activeIdentity: widget.identity,
                            onRefresh: widget.onAccountsChanged,
                            relayService: widget.relayService,
                            relays: widget.relays,
                          ),
                          icon: const Icon(Icons.switch_account),
                          label: const Text('Accounts'),
                        ),
                      ],
                    ),
                  ),
                  // Secondary + destructive actions live behind ⋮ so they
                  // stop competing with the primary row. 'Remove' routes
                  // into main.dart's confirmation dialog — destructive
                  // account operations never fire directly (beta #3).
                  PopupMenuButton<String>(
                    tooltip: 'More profile actions',
                    icon: const Icon(Icons.more_vert),
                    onSelected: (value) {
                      if (value == 'njump') {
                        launchUrl(
                          Uri.parse(
                            'https://njump.me/${widget.identity.npub}',
                          ),
                          mode: LaunchMode.externalApplication,
                        );
                      } else if (value == 'remove') {
                        widget.onRemoveIdentity();
                      }
                    },
                    itemBuilder: (context) => <PopupMenuEntry<String>>[
                      const PopupMenuItem(
                        value: 'njump',
                        child: ListTile(
                          leading: Icon(Icons.open_in_new),
                          title: Text('View on njump'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remove',
                        child: ListTile(
                          leading: Icon(
                            Icons.delete_outline,
                            color: Theme.of(context).colorScheme.error,
                          ),
                          title: Text(
                            widget.identity.type == IdentityType.localKey
                                ? 'Remove local key'
                                : 'Remove account',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // Stats presentation (beta redesign #4): number above label,
            // tap to switch section; the tabs themselves stay plain.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: _ProfileStatsBar(
                notes: notes.length + _pinned.length,
                polls: pollCount,
                replies: replies.length,
                controller: _tabs,
              ),
            ),
            const SizedBox(height: 4),
            TabBar(
              controller: _tabs,
              tabs: const [
                Tab(text: 'Notes'),
                Tab(text: 'Polls'),
                Tab(text: 'Replies'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: _notesWithPins(notes),
                  ),
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: _pollCards(),
                  ),
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: _notesTab(replies),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Widget _bannerGradient() => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF7C3AED), Color(0xFF4C1D95)],
          ),
        ),
      );
}

/// Number-above-label statistics row (beta redesign #4). Each cell taps
/// through to its section via [controller].
class _ProfileStatsBar extends StatelessWidget {
  const _ProfileStatsBar({
    required this.notes,
    required this.polls,
    required this.replies,
    required this.controller,
  });

  final int notes;
  final int polls;
  final int replies;
  final TabController controller;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    Widget cell(int count, String label, int index) => Expanded(
          child: InkWell(
            onTap: () => controller.animateTo(index),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  Text(
                    '$count',
                    style: textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  Text(label, style: textTheme.bodySmall),
                ],
              ),
            ),
          ),
        );

    return Row(
      children: [
        cell(notes, 'Notes', 0),
        cell(polls, 'Polls', 1),
        cell(replies, 'Replies', 2),
      ],
    );
  }
}
