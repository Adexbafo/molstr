import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/http_url_policy.dart';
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
import '../../ui/theme/app_design_tokens.dart';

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
    this.refreshToken = 0,
    this.onProfileChanged,
  });

  final Identity identity;
  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final bool loadImages;
  final VoidCallback onRemoveIdentity;
  final VoidCallback onAccountsChanged;
  final int refreshToken;
  final VoidCallback? onProfileChanged;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage>
    with SingleTickerProviderStateMixin {
  /// The relay layer accepts at most 60 ids per count request.
  static const _countBatchSize = 60;

  late final TabController _tabs;
  FeedResult? _result;
  ProfileMetadata? _displayProfile;
  int _loadGeneration = 0;
  late List<String> _scopeRelays;
  List<NostrEvent> _pinned = const [];
  Map<String, NoteEngagement> _engagement = const {};
  int _engagementGeneration = 0;
  bool _loading = false;
  bool _refreshPending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _scopeRelays = List.unmodifiable(widget.relays);
    _load();
  }

  @override
  void didUpdateWidget(covariant ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged = oldWidget.identity.pubkey != widget.identity.pubkey ||
        oldWidget.identity.type != widget.identity.type ||
        !identical(oldWidget.relayService, widget.relayService) ||
        _scopeRelays.join('\n') != widget.relays.join('\n');
    if (scopeChanged) {
      // Never let another account/relay scope's late feed, pins or metadata
      // overwrite this header. Main also keys accounts, but this page is safe
      // when retained directly or when its relay service/list is replaced.
      _loadGeneration++;
      _pinGeneration++;
      _engagementGeneration++;
      _scopeRelays = List.unmodifiable(widget.relays);
      _result = null;
      _displayProfile = null;
      _pinned = const [];
      _engagement = const {};
      _loading = false;
      _refreshPending = false;
      _tabs.index = 0;
      _load();
    } else if (oldWidget.refreshToken != widget.refreshToken) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) {
      _refreshPending = true;
      return;
    }
    final generation = ++_loadGeneration;
    _pinGeneration++;
    _engagementGeneration++;
    final pubkey = widget.identity.pubkey;
    final service = widget.relayService;
    final relays = List<String>.of(_scopeRelays);
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await service.fetchFeed(
        relays,
        limit: 50,
        authors: [pubkey],
      );

      if (!mounted || generation != _loadGeneration) return;

      setState(() {
        // A transient Tor outage is not an empty profile. Retain the last
        // successful result and counts until a relay actually answers.
        if (result.connectedRelays.isNotEmpty || _result == null) {
          _result = result;
          _engagement = const {};
        }
        _error = result.connectedRelays.isEmpty
            ? 'No relay responded. Showing any previously loaded profile.'
            : null;
        _loading = false;
      });

      // Render the feed immediately; pin lookups must not add another Tor
      // timeout to first paint. Retain engagement on a transient relay outage.
      if (identical(_result, result)) unawaited(_loadEngagement(result));
      unawaited(_loadPins());
      if (_profile == null) {
        // Feed quorum is about notes, not kind-0 coverage. A cold account
        // switch can return notes from a subset with no self metadata. Make
        // one display-only query to the configured relays, rather than making
        // the user Refresh the whole profile. No signer/provider call or loop.
        unawaited(_loadDisplayProfile(generation, service, relays, pubkey));
      }
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;

      setState(() {
        _loading = false;
        _error = 'Could not load your profile from your relays.';
      });
    } finally {
      if (mounted && generation == _loadGeneration && _refreshPending) {
        _refreshPending = false;
        unawaited(_load());
      }
    }
  }

  // Display-only signed metadata; never used as payment/provider authority.
  ProfileMetadata? get _profile {
    final pubkey = widget.identity.pubkey;
    return widget.relayService.retainedDisplayProfiles([pubkey])[pubkey] ??
        _result?.profiles[pubkey] ??
        _displayProfile;
  }

  Future<void> _loadDisplayProfile(int generation, RelayService service,
      List<String> relays, String pubkey) async {
    try {
      final profiles = await service.fetchDisplayProfiles(relays, [pubkey]);
      if (!mounted || generation != _loadGeneration) return;
      final profile = profiles[pubkey];
      if (profile != null) setState(() => _displayProfile = profile);
    } catch (_) {
      // A failed optional lookup is not an empty identity. Manual refresh
      // remains available; there is no timer, silent retry or new relay.
    }
  }

  int _pinGeneration = 0;
  Future<void> _loadPins() async {
    final generation = ++_pinGeneration;
    final pubkey = widget.identity.pubkey;
    final loadGeneration = _loadGeneration;
    try {
      final pins = await fetchPinnedNotes(
        relayService: widget.relayService,
        pubkey: pubkey,
        relays: widget.relays,
      );
      if (!mounted ||
          generation != _pinGeneration ||
          loadGeneration != _loadGeneration ||
          widget.identity.pubkey != pubkey) {
        return;
      }
      if (pins != null) setState(() => _pinned = pins);
      final result = _result;
      if (result != null) unawaited(_loadEngagement(result));
    } catch (_) {/* Retain last successful pins during Tor outages. */}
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
  Widget _card(NostrEvent event, FeedResult result,
      {bool showReplyContext = false}) {
    if (event.kind == 1068) {
      final poll = PollData.fromEvent(event);
      if (poll != null) {
        return PollCard(
          key: ValueKey('poll:${event.id}'),
          poll: poll,
          profile: event.pubkey == widget.identity.pubkey
              ? _profile
              : result.profiles[event.pubkey],
          provenance: relayProvenance(result.noteRelays[event.id]),
          loadImages: widget.loadImages,
          engagement: _engagement[event.id],
        );
      }
    }
    return NoteCard(
      key: ValueKey('note:${event.id}'),
      event: event,
      profile: event.pubkey == widget.identity.pubkey
          ? _profile
          : result.profiles[event.pubkey],
      provenance: relayProvenance(result.noteRelays[event.id]),
      loadImages: widget.loadImages,
      engagement: _engagement[event.id],
      showReplyContext: showReplyContext,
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

  List<Widget> _notesTab(List<NostrEvent> notes,
      {bool showReplyContext = false}) {
    if (notes.isEmpty) return _emptyNotes();
    final result = _result!;
    return [
      for (final note in notes)
        Padding(
          key: ValueKey('note:${note.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _card(note, result, showReplyContext: showReplyContext),
        ),
    ];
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
      for (final event in _pinned)
        Padding(
          key: ValueKey('pinned:${event.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _card(event, result),
        ),
      if (notes.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 8),
          child: Text('Notes', style: theme.textTheme.titleSmall),
        ),
      for (final note in notes)
        Padding(
          key: ValueKey('note:${note.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _card(note, result),
        ),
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
        Padding(
          key: ValueKey('poll:${poll.event.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: PollCard(
            key: ValueKey(poll.event.id),
            poll: poll,
            profile: poll.event.pubkey == widget.identity.pubkey
                ? _profile
                : result.profiles[poll.event.pubkey],
            provenance: relayProvenance(result.noteRelays[poll.event.id]),
            loadImages: widget.loadImages,
            engagement: _engagement[poll.event.id],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final profile = _profile;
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
    final hasBanner = widget.loadImages && isSafeRemoteMediaUrl(banner);

    // Beta day-2 #3/#4: ONE unified scroll — banner, identity and actions
    // scroll away with the note cards; the Notes/Polls/Replies tabs stay
    // pinned (NestedScrollView).
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: MolStrWidths.profileMax),
        child: NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            SliverToBoxAdapter(
              child: Column(
                children: [
                  SizedBox(
                    height: hasBanner ? 104 : 64,
                    width: double.infinity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        hasBanner
                            ? Image.network(
                                banner!.trim(),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => _bannerGradient(),
                              )
                            : _bannerGradient(),
                        PositionedDirectional(
                          top: 8,
                          start: 12,
                          child: Chip(
                            key: const ValueKey('profile-identity-type'),
                            avatar: const Icon(Icons.badge_outlined, size: 16),
                            label: Text(switch (widget.identity.type) {
                              IdentityType.localKey => 'Local',
                              IdentityType.amber => 'Amber',
                              IdentityType.bunker => 'Bunker',
                            }),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MolStrAvatar(
                          name: name,
                          picture: picture,
                          loadImages: widget.loadImages,
                          radius: 34,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 2),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () =>
                                    _copy(widget.identity.npub, 'npub copied.'),
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          shortNpub(widget.identity.npub),
                                          overflow: TextOverflow.ellipsis,
                                          style: tokens.mono.copyWith(
                                            fontSize: 12,
                                            color: tokens.textMuted,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Icon(
                                        Icons.copy,
                                        size: 13,
                                        color: tokens.textMuted,
                                      ),
                                    ],
                                  ),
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
                              if (InteractionsScope.of(context)?.wotSnapshot
                                  case final wot?) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Web of Trust · '
                                  '${wot.directFollows.length} direct · '
                                  '${wot.secondHopCount} extended',
                                  style: tabularStyle(
                                    textTheme.bodySmall?.copyWith(
                                      color: tokens.statusSecure,
                                    ),
                                  ),
                                ),
                              ],
                              if (profile?.about != null) ...[
                                const SizedBox(height: 8),
                                Text(
                                  profile!.about!,
                                  style: textTheme.bodyMedium,
                                ),
                              ],
                              if (lud16 != null) ...[
                                const SizedBox(height: 8),
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () =>
                                      _copy(lud16, 'Lightning address copied.'),
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 2),
                                    child: Row(
                                      children: [
                                        Icon(Icons.bolt,
                                            size: 16,
                                            color: tokens.statusWarning),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            lud16,
                                            style: tokens.mono.copyWith(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                              if (moneroAddress != null) ...[
                                const SizedBox(height: 4),
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () => _copy(
                                      moneroAddress, 'Monero address copied.'),
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 2),
                                    child: Row(
                                      children: [
                                        Icon(Icons.lock_outline,
                                            size: 16,
                                            color: tokens.accentPrimary),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            moneroAddress,
                                            style: tokens.mono.copyWith(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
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
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Primary actions (beta redesign #3): what you do often.
                        Expanded(
                          child: _ProfileActions(
                            compact: MediaQuery.sizeOf(context).width < 600,
                            onEdit: _openEditor,
                            onSaved: _openSaved,
                            onAccounts: _openAccounts,
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Secondary + destructive actions live behind ⋮ so they
                        // stop competing with the primary row.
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
                ],
              ),
            ),
            // Counts live in the tab labels only (beta day-2 #13).
            SliverPersistentHeader(
              pinned: true,
              delegate: _PinnedTabBarDelegate(
                tabBar: TabBar(
                  controller: _tabs,
                  labelStyle: tabularStyle(textTheme.labelLarge),
                  unselectedLabelStyle: tabularStyle(textTheme.labelLarge),
                  tabs: [
                    Tab(text: 'Notes (${notes.length + _pinned.length})'),
                    Tab(text: 'Polls ($pollCount)'),
                    Tab(text: 'Replies (${replies.length})'),
                  ],
                ),
              ),
            ),
          ],
          body: TabBarView(
            controller: _tabs,
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: _notesWithPins(notes),
              ),
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: _pollCards(),
              ),
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: _notesTab(replies, showReplyContext: true),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openEditor() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProfileEditorPage(
          identityService: widget.identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          current: _profile,
          loadImages: widget.loadImages,
        ),
      ),
    );
    if (saved == true && mounted) {
      _load();
      widget.onProfileChanged?.call();
    }
  }

  void _openSaved() {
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
  }

  void _openAccounts() {
    showAccountSwitcherSheet(
      context: context,
      identityService: widget.identityService,
      activeIdentity: widget.identity,
      onRefresh: widget.onAccountsChanged,
      relayService: widget.relayService,
      loadImages: widget.loadImages,
      relays: widget.relays,
    );
  }

  static Widget _bannerGradient() => const DecoratedBox(
        decoration: BoxDecoration(gradient: MolStrBrand.bannerGradient),
      );
}

/// Keeps the Notes/Polls/Replies tabs visible while the profile header
/// scrolls away (beta day-2 #3: one unified scroll).
class _PinnedTabBarDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedTabBarDelegate({required this.tabBar});

  final TabBar tabBar;

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final tokens = context.tokens;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(color: tokens.borderSubtle),
          bottom: BorderSide(color: tokens.borderSubtle),
        ),
      ),
      child: tabBar,
    );
  }

  @override
  bool shouldRebuild(covariant _PinnedTabBarDelegate oldDelegate) =>
      oldDelegate.tabBar != tabBar;
}

/// Primary profile actions: icons only on compact (phone) widths —
/// beta day-2 #3 — labeled buttons retained on desktop widths.
class _ProfileActions extends StatelessWidget {
  const _ProfileActions({
    required this.compact,
    required this.onEdit,
    required this.onSaved,
    required this.onAccounts,
  });

  final bool compact;
  final VoidCallback onEdit;
  final VoidCallback onSaved;
  final VoidCallback onAccounts;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (compact) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          IconButton.outlined(
            tooltip: 'Edit profile',
            style: IconButton.styleFrom(
              side: BorderSide(color: tokens.borderSubtle),
            ),
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 20),
          ),
          IconButton.outlined(
            tooltip: 'Saved notes',
            style: IconButton.styleFrom(
              side: BorderSide(color: tokens.borderSubtle),
            ),
            onPressed: onSaved,
            icon: const Icon(Icons.bookmarks_outlined, size: 20),
          ),
          IconButton.outlined(
            tooltip: 'Accounts',
            style: IconButton.styleFrom(
              side: BorderSide(color: tokens.borderSubtle),
            ),
            onPressed: onAccounts,
            icon: const Icon(Icons.switch_account, size: 20),
          ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          onPressed: onEdit,
          icon: const Icon(Icons.edit_outlined),
          label: const Text('Edit profile'),
        ),
        OutlinedButton.icon(
          onPressed: onSaved,
          icon: const Icon(Icons.bookmarks_outlined),
          label: const Text('Saved'),
        ),
        OutlinedButton.icon(
          onPressed: onAccounts,
          icon: const Icon(Icons.switch_account),
          label: const Text('Accounts'),
        ),
      ],
    );
  }
}
