import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/engagement_observations.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/reply_spam.dart';
import '../../core/payments/zap_receipt.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_avatar.dart';
import '../widgets/nip05_badge.dart';
import '../widgets/wot_badge.dart';
import 'note_card.dart';
import 'poll_card.dart';

class ThreadPage extends StatefulWidget {
  const ThreadPage({
    super.key,
    required this.parent,
    required this.parentProfile,
    required this.interactions,
    required this.loadImages,
    this.onReplySent,
    this.showReplyContext = false,
    this.initialTab = 0,
    this.initialEngagement,
  });

  final NostrEvent parent;
  final ProfileMetadata? parentProfile;
  final Interactions interactions;
  final bool loadImages;
  final VoidCallback? onReplySent;
  final bool showReplyContext;
  final int initialTab;
  final NoteEngagement? initialEngagement;

  @override
  State<ThreadPage> createState() => _ThreadPageState();
}

class _ThreadPageState extends State<ThreadPage> {
  static const _countBatchSize = 60;

  final _controller = TextEditingController();
  final _nestedScroll = GlobalKey<NestedScrollViewState>();
  final _threadScroll = ScrollController(keepScrollOffset: false);
  NoteInteractions? _interactions;
  Map<String, NoteEngagement> _childEngagement = const {};
  int _engagementGeneration = 0;
  bool _loading = true;
  bool _sending = false;
  bool _hideLikelySpam = true;
  int _loadGeneration = 0;
  NostrEvent? _replyParent;
  bool _parentUnavailable = false;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.showReplyContext) _loadReplyParent();
  }

  Future<void> _loadReplyParent() async {
    final id = directReplyTarget(widget.parent.tags);
    if (id == null || id == widget.parent.id) return;
    try {
      final result = await widget.interactions.relayService.queryEvents(
        {
          'ids': [id],
          'limit': 1
        },
        widget.interactions.relays,
      );
      if (!mounted) return;
      setState(() {
        _replyParent = result.events.where((e) => e.id == id).firstOrNull;
        _parentUnavailable = _replyParent == null;
      });
      if (_replyParent != null) {
        unawaited(_loadChildEngagement(_interactions));
      }
    } catch (_) {
      if (mounted) setState(() => _parentUnavailable = true);
    }
  }

  @override
  void dispose() {
    _threadScroll.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final observationScope = widget.interactions.engagementScope;
    if (mounted) setState(() => _loading = true);
    try {
      final data = await widget.interactions.relayService.fetchNoteInteractions(
        widget.parent.id,
        widget.interactions.relays,
      );
      if (!mounted || generation != _loadGeneration) return;
      if (!widget.interactions.isEngagementScopeCurrent(observationScope)) {
        setState(() => _loading = false);
        return;
      }
      widget.interactions
          .observeThread(observationScope, widget.parent.id, data);
      // Show verified interactions immediately, even if author metadata is slow.
      setState(() {
        _interactions = data;
        _loading = false;
      });
      unawaited(_loadChildEngagement(data));
      final enriched = await _withParentProfile(data);
      if (!mounted ||
          generation != _loadGeneration ||
          !widget.interactions.isEngagementScopeCurrent(observationScope) ||
          identical(enriched, data)) {
        return;
      }
      setState(() => _interactions = enriched);
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _loading = false);
      _message('Could not load interactions. Use refresh to try again.');
    }
  }

  void _refreshInteractions() => unawaited(_load());

  Future<void> _loadChildEngagement(NoteInteractions? data) async {
    final generation = ++_engagementGeneration;
    final ids = <String>{
      if (_replyParent != null) _replyParent!.id,
      if (data != null) ...[
        for (final reply in data.replies) reply.id,
        for (final quote in data.quotes) quote.id,
      ],
    }.toList();
    if (ids.isEmpty || widget.interactions.relays.isEmpty) return;

    try {
      for (var start = 0; start < ids.length; start += _countBatchSize) {
        final next = start + _countBatchSize;
        final end = next < ids.length ? next : ids.length;
        final counts =
            await widget.interactions.relayService.fetchNoteEngagement(
          ids.sublist(start, end),
          widget.interactions.relays,
          onPartial: (partial) {
            if (!mounted || generation != _engagementGeneration) return;
            setState(
                () => _childEngagement = {..._childEngagement, ...partial});
          },
        );
        if (!mounted || generation != _engagementGeneration) return;
        setState(() => _childEngagement = {..._childEngagement, ...counts});
      }
    } catch (_) {
      // Child engagement counts are optional; cards remain interactive.
    }
  }

  /// Day-5 finding #2: the parent card must show the author's display name,
  /// npub, and NIP-05. `fetchNoteInteractions` only resolves profiles for
  /// interaction authors, so the parent author is fetched explicitly when
  /// the caller did not already supply one.
  Future<NoteInteractions> _withParentProfile(NoteInteractions data) async {
    if (widget.parentProfile != null ||
        data.profiles.containsKey(widget.parent.pubkey)) {
      return data;
    }
    try {
      final query = await widget.interactions.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': [widget.parent.pubkey],
        },
        widget.interactions.relays,
      );
      ProfileMetadata? newest;
      for (final event in query.events) {
        final candidate = ProfileMetadata.fromKind0(event);
        if (candidate != null &&
            (newest == null || candidate.createdAt > newest.createdAt)) {
          newest = candidate;
        }
      }
      if (newest != null) {
        return NoteInteractions(
          replies: data.replies,
          quotes: data.quotes,
          likes: data.likes,
          reposts: data.reposts,
          zaps: data.zaps,
          profiles: {...data.profiles, widget.parent.pubkey: newest},
          eventRelays: data.eventRelays,
          connectedRelays: data.connectedRelays,
          failedRelays: data.failedRelays,
        );
      }
    } catch (_) {
      // The parent card still renders with the npub fallback.
    }
    return data;
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    if (!widget.interactions.canSign) {
      _message('Connect a key in Profile to reply.');
      return;
    }
    setState(() => _sending = true);
    try {
      final ok = await widget.interactions.reply(widget.parent, text);
      if (!mounted) return;
      if (ok > 0) {
        _controller.clear();
        widget.onReplySent?.call();
        _message('Reply published to at least $ok relay${ok == 1 ? '' : 's'}.');
        _refreshInteractions();
      } else {
        _message('No relay accepted the reply.');
      }
    } on PublishOutcomeUnknown {
      _message(
          'Could not confirm publication. Check the thread before retrying.');
    } catch (_) {
      _message('Could not sign or publish the reply.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _copyNpub(String npub) async {
    await Clipboard.setData(ClipboardData(text: npub));
    _message('Author npub copied.');
  }

  Widget _buildNoteList(
    List<NostrEvent> events,
    String emptyMessage,
  ) {
    if (_loading && _interactions == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final data = _interactions;
    if (data == null || events.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(emptyMessage, textAlign: TextAlign.center),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: events.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = events[index];
        return NoteCard(
          event: item,
          profile: data.profiles[item.pubkey],
          provenance: relayProvenance(data.eventRelays[item.id]),
          loadImages: widget.loadImages,
          engagement: _childEngagement[item.id],
          onInteractionPublished: () =>
              unawaited(_loadChildEngagement(_interactions)),
        );
      },
    );
  }

  Widget _buildReplies(List<NostrEvent> replies) {
    final data = _interactions;
    final flagged =
        replies.where((event) => isLikelyReplySpam(event.content)).length;
    final shown = _hideLikelySpam
        ? replies.where((event) => !isLikelyReplySpam(event.content)).toList()
        : replies;
    final loading = _loading && data == null;
    final hasEmptyState = loading || shown.isEmpty;
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: 1 + (hasEmptyState ? 1 : shown.length),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  label: const Text('Hide likely spam'),
                  selected: _hideLikelySpam,
                  onSelected: (value) =>
                      setState(() => _hideLikelySpam = value),
                ),
                Text(
                  _hideLikelySpam
                      ? '$flagged hidden · tap to show all'
                      : 'Showing all · $flagged flagged',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          );
        }
        if (loading) return const Center(child: CircularProgressIndicator());
        if (shown.isEmpty || data == null) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              replies.isEmpty
                  ? 'No replies observed on your relays yet.'
                  : 'All observed replies were flagged as likely spam. Turn off the filter to review them.',
              textAlign: TextAlign.center,
            ),
          );
        }
        final item = shown[index - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: NoteCard(
            event: item,
            profile: data.profiles[item.pubkey],
            provenance: relayProvenance(data.eventRelays[item.id]),
            loadImages: widget.loadImages,
            engagement: _childEngagement[item.id],
            onInteractionPublished: () =>
                unawaited(_loadChildEngagement(_interactions)),
          ),
        );
      },
    );
  }

  List<ZapSenderInfo> _zapSenders(NoteInteractions data) {
    final totals = <String, int>{};
    for (final receipt in data.zaps) {
      final zap = validateZapReceipt(receipt);
      if (zap == null) continue;
      totals[zap.senderPubkey] =
          (totals[zap.senderPubkey] ?? 0) + zap.amountMsats ~/ 1000;
    }
    final senders = [
      for (final entry in totals.entries)
        ZapSenderInfo(
            pubkey: entry.key,
            name: data.profiles[entry.key]?.bestName ??
                shortNpub(Nip19.npubFromHex(entry.key)),
            picture: data.profiles[entry.key]?.picture,
            sats: entry.value)
    ];
    return senders..sort((a, b) => a.name.compareTo(b.name));
  }

  Widget _buildUserList(
    List<NostrEvent> events,
    String emptyMessage, {
    // Day-3 beta #7: kind-9735 receipts are published by the zap service,
    // so the visible sender must come from the embedded kind-9734 request.
    String? Function(NostrEvent event)? senderOf,
  }) {
    if (_loading && _interactions == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final data = _interactions;
    if (data == null || events.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(emptyMessage, textAlign: TextAlign.center),
        ),
      );
    }

    final textTheme = Theme.of(context).textTheme;

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: events.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = events[index];
        final shownPubkey = senderOf?.call(item) ?? item.pubkey;
        final npub = shownPubkey == item.pubkey
            ? item.authorNpub
            : Nip19.npubFromHex(shownPubkey);
        final profile = data.profiles[shownPubkey];
        final name = profile?.bestName ?? shortNpub(npub);
        final provenance = relayProvenance(data.eventRelays[item.id]);
        final wotScore = widget.interactions.wotSnapshot?.scoreFor(shownPubkey);

        return Card(
          child: ListTile(
            leading: MolStrAvatar(
              name: name,
              picture: profile?.picture,
              loadImages: widget.loadImages,
            ),
            title: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (name != shortNpub(npub))
                  Text(
                    shortNpub(npub),
                    style: context.tokens.mono.copyWith(
                      fontSize: 11.5,
                      color: context.tokens.textMuted,
                    ),
                  ),
                if (profile?.nip05 != null)
                  Nip05Badge(identifier: profile!.nip05!, pubkey: shownPubkey),
                if (wotScore != null && wotScore.compactLabel != null) ...[
                  const SizedBox(height: 2),
                  WotBadge(score: wotScore),
                ],
                Text(
                  '${formatTimestamp(item.createdAt)}'
                  '${provenance.isNotEmpty ? ' · $provenance' : ''}',
                  style: tabularStyle(textTheme.bodySmall),
                ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Copy npub',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () => _copyNpub(npub),
                ),
                IconButton(
                  tooltip: 'Open profile on njump.me',
                  icon: const Icon(Icons.open_in_new, size: 18),
                  onPressed: () => launchUrl(
                    Uri.parse('https://njump.me/$npub'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _interactions;
    final replies = [...?data?.replies]..sort((a, b) {
        final newest = b.createdAt.compareTo(a.createdAt);
        return newest != 0 ? newest : a.id.compareTo(b.id);
      });
    final likes = data?.likes ?? const <NostrEvent>[];
    final reposts = data?.reposts ?? const <NostrEvent>[];
    final quotes = data?.quotes ?? const <NostrEvent>[];

    final observedParent = data != null
        ? NoteEngagement(
            replies: replies.length,
            replyEventIds:
                Set<String>.unmodifiable(replies.map((event) => event.id)),
            likes: likes.length,
            likeAuthors:
                Set<String>.unmodifiable(likes.map((event) => event.pubkey)),
            reposts: reposts.length,
            quotes: quotes.length,
            quoteEventIds:
                Set<String>.unmodifiable(quotes.map((event) => event.id)),
            repostAuthors:
                Set<String>.unmodifiable(reposts.map((event) => event.pubkey)),
            zapSats: data.totalZapSats,
            // Day-3 beta #7: name the verified zap senders on the parent
            // card too (receipts carry the kind-9734 sender pubkey).
            zapSenders: _zapSenders(data),
          )
        : null;

    final parentEngagement =
        reconcileEngagement(observedParent, widget.initialEngagement);

    return DefaultTabController(
      initialIndex: widget.initialTab,
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Thread & Interactions'),
          actions: [
            IconButton(
              tooltip: 'Show original note',
              icon: const Icon(Icons.vertical_align_top),
              onPressed: () {
                // NestedScrollView has independent outer/header and inner/tab
                // positions. Reset both; a scrolled inner list otherwise keeps
                // the original collapsed despite moving only the outer one.
                final state = _nestedScroll.currentState;
                if (state == null) return;
                for (final position
                    in state.innerController.positions.toList()) {
                  position.jumpTo(position.minScrollExtent);
                }
                for (final position
                    in state.outerController.positions.toList()) {
                  position.jumpTo(position.minScrollExtent);
                }
              },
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
        body: InteractionsScope(
          interactions: widget.interactions,
          child: Center(
            child: ConstrainedBox(
              constraints:
                  const BoxConstraints(maxWidth: MolStrWidths.profileMax),
              child: Column(
                children: [
                  Expanded(
                    child: NestedScrollView(
                      key: _nestedScroll,
                      controller: _threadScroll,
                      headerSliverBuilder: (context, _) => [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (_replyParent != null) ...[
                                  Text('Replying to',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelMedium),
                                  if (PollData.fromEvent(_replyParent!)
                                      case final parentPoll?)
                                    PollCard(
                                      poll: parentPoll,
                                      profile: _interactions
                                          ?.profiles[_replyParent!.pubkey],
                                      provenance: '',
                                      loadImages: widget.loadImages,
                                      engagement:
                                          _childEngagement[_replyParent!.id],
                                    )
                                  else
                                    NoteCard(
                                      event: _replyParent!,
                                      profile: _interactions
                                          ?.profiles[_replyParent!.pubkey],
                                      provenance: '',
                                      loadImages: widget.loadImages,
                                      engagement:
                                          _childEngagement[_replyParent!.id],
                                      onInteractionPublished: () => unawaited(
                                        _loadChildEngagement(_interactions),
                                      ),
                                    ),
                                  const SizedBox(height: 8),
                                ] else if (_parentUnavailable)
                                  const Text(
                                      'Parent note unavailable on your relays.'),
                                if (PollData.fromEvent(widget.parent)
                                    case final poll?)
                                  PollCard(
                                    poll: poll,
                                    profile: _interactions
                                            ?.profiles[widget.parent.pubkey] ??
                                        widget.parentProfile,
                                    provenance: '',
                                    loadImages: widget.loadImages,
                                    engagement: parentEngagement,
                                    inThread: true,
                                    onInteractionPublished:
                                        _refreshInteractions,
                                  )
                                else
                                  NoteCard(
                                    event: widget.parent,
                                    profile: _interactions
                                            ?.profiles[widget.parent.pubkey] ??
                                        widget.parentProfile,
                                    provenance: '',
                                    loadImages: widget.loadImages,
                                    engagement: parentEngagement,
                                    inThread: true,
                                    onInteractionPublished:
                                        _refreshInteractions,
                                  ),
                                const SizedBox(height: 6),
                                Text(
                                  'Interactions observed on your connected relays.',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: TabBar(
                            isScrollable: true,
                            tabs: [
                              Tab(text: 'Replies (${replies.length})'),
                              Tab(text: 'Likes (${likes.length})'),
                              Tab(text: 'Reposts (${reposts.length})'),
                              Tab(text: 'Quotes (${quotes.length})'),
                              Tab(
                                text: 'Zaps (unavailable)',
                              ),
                            ],
                          ),
                        ),
                      ],
                      body: TabBarView(
                        children: [
                          _buildReplies(replies),
                          _buildUserList(
                            likes,
                            'No likes observed on your relays yet.',
                          ),
                          _buildUserList(
                            reposts,
                            'No reposts observed on your relays yet.',
                          ),
                          _buildNoteList(
                            quotes,
                            'No quote notes observed on your relays yet.',
                          ),
                          _buildUserList(
                            data?.zaps ?? const <NostrEvent>[],
                            'Zap verification is temporarily unavailable; totals and senders are hidden.',
                            senderOf: (event) =>
                                validateZapReceipt(event)?.senderPubkey,
                          ),
                        ],
                      ),
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              enabled: !_sending,
                              minLines: 1,
                              maxLines: 4,
                              decoration: InputDecoration(
                                hintText: widget.interactions.canSign
                                    ? 'Write a public reply…'
                                    : 'Connect a key in Profile to reply',
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: _sending ? null : _send,
                            child: _sending
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Text('Reply'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
