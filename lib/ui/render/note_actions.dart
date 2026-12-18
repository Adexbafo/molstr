import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/accepted_reply_observations.dart';
import '../../core/nostr/engagement_observations.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/nostr_lists.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/payments/monero.dart';
import '../payments/monero_sheet.dart';
import '../payments/zap_sheet.dart';
import '../payments/verified_zap_button.dart';
import '../theme/app_design_tokens.dart';
import 'thread_page.dart';

class NoteActionBar extends StatefulWidget {
  const NoteActionBar({
    super.key,
    required this.event,
    required this.profile,
    required this.loadImages,
    this.engagement,
    this.inThread = false,
    this.showReplyContext = false,
    this.overflowOnly = false,
    this.showOverflow = true,
    this.onInteractionPublished,
  });

  final NostrEvent event;
  final ProfileMetadata? profile;
  final bool loadImages;
  final NoteEngagement? engagement;
  final bool inThread;
  final bool showReplyContext;
  final bool overflowOnly;
  final bool showOverflow;
  final VoidCallback? onInteractionPublished;

  @override
  State<NoteActionBar> createState() => _NoteActionBarState();
}

class _NoteActionBarState extends State<NoteActionBar> {
  bool _busy = false;

  EngagementObservations? _observations;
  Interactions? _observationInteractions;
  EngagementScope? _observationScope;
  NoteEngagement? _sharedEngagement;

  void _observationsChanged() {
    if (!mounted ||
        _observationInteractions?.isEngagementScopeCurrent(_observationScope) !=
            true) {
      return;
    }
    final next = _observations?.read(_observationScope, widget.event.id);
    if (identical(next, _sharedEngagement)) return;
    setState(() => _sharedEngagement = next);
  }

  NoteEngagement? _engagementFor(Interactions? interactions) {
    if (interactions == null) return widget.engagement;
    return reconcileEngagement(
        widget.engagement,
        interactions.relayService.engagementObservations
            .read(interactions.engagementScope, widget.event.id));
  }

  bool _hasObservedLike(Interactions? interactions, String? viewer) {
    if (viewer == null) return false;
    if (widget.engagement?.likeAuthors?.contains(viewer) ?? false) return true;
    if (interactions == null) return false;
    return interactions.relayService.engagementObservations
            .read(interactions.engagementScope, widget.event.id)
            ?.likeAuthors
            ?.contains(viewer) ??
        false;
  }

  bool _listStateLoaded = false;
  EngagementScope? _listScope;
  bool _listBusy = false;
  String? _myPubkey;
  bool _bookmarked = false;
  bool _pinned = false;

  AcceptedReplyObservations? _acceptedReplies;
  Set<String> _localReplyIds = const {};
  String? _replyViewer;
  IdentityService? _replyIdentity;
  int? _replyIdentityGeneration;

  void _acceptedRepliesChanged() {
    if (!mounted ||
        _replyViewer == null ||
        _replyIdentity?.isMutatingCredentials == true ||
        _replyIdentity?.mutationGeneration != _replyIdentityGeneration) {
      return;
    }

    final ids = _acceptedReplies?.idsFor(_replyViewer!, widget.event.id) ??
        const <String>{};

    // Immutable sets retain identity for unrelated targets/accounts.
    if (identical(ids, _localReplyIds)) {
      return;
    }

    setState(() => _localReplyIds = ids);
  }

  @override
  void dispose() {
    _acceptedReplies?.removeListener(_acceptedRepliesChanged);
    _observations?.removeListener(_observationsChanged);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final interactions = InteractionsScope.of(context);
    final shared = interactions?.relayService.engagementObservations;
    if (!identical(shared, _observations)) {
      _observations?.removeListener(_observationsChanged);
      _observations = shared;
      _observations?.addListener(_observationsChanged);
    }
    final observations = interactions?.relayService.acceptedReplies;
    if (!identical(observations, _acceptedReplies)) {
      _acceptedReplies?.removeListener(_acceptedRepliesChanged);
      _acceptedReplies = observations;
      _acceptedReplies?.addListener(_acceptedRepliesChanged);
    }
    final scope = interactions?.engagementScope;
    if (_listStateLoaded && scope == _listScope) return;
    _listScope = scope;
    _myPubkey = null;
    _bookmarked = false;
    _pinned = false;
    _listStateLoaded = true;
    _loadListState();
  }

  @override
  void didUpdateWidget(covariant NoteActionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.event.id != widget.event.id) {
      _refreshListFlags();
    }
  }

  NostrListService _listsFor(Interactions interactions) => NostrListService(
        identityService: interactions.identityService,
        relayService: interactions.relayService,
        preferences: interactions.preferences,
      );

  Future<void> _loadListState() async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) return;
    final scope = interactions.engagementScope;
    final me = await interactions.identityService.currentIdentity();
    if (!mounted ||
        me == null ||
        !interactions.isEngagementScopeCurrent(scope) ||
        scope != _listScope) {
      return;
    }
    _myPubkey = me.pubkey;
    _refreshListFlags();
  }

  void _refreshListFlags() {
    final interactions = InteractionsScope.of(context);
    final me = _myPubkey;
    if (interactions == null || me == null) return;
    final lists = _listsFor(interactions);
    final id = widget.event.id.toLowerCase();
    setState(() {
      _bookmarked = lists.cachedIds(me, kBookmarkListKind).contains(id);
      _pinned = lists.cachedIds(me, kPinListKind).contains(id);
    });
  }

  bool get _isOwnNote =>
      _myPubkey != null && widget.event.pubkey.toLowerCase() == _myPubkey;

  Future<void> _toggleList(int kind) async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile first.');
      return;
    }
    if (_listBusy) return;
    final scope = interactions.engagementScope;
    if (!interactions.isEngagementScopeCurrent(_listScope)) {
      _message('Account changed. Reopen this note before changing a list.');
      return;
    }

    final isBookmark = kind == kBookmarkListKind;
    final add = isBookmark ? !_bookmarked : !_pinned;

    setState(() => _listBusy = true);
    ListUpdateResult result;
    try {
      result = await _listsFor(interactions).toggle(
        kind: kind,
        eventId: widget.event.id,
        add: add,
        relays: interactions.relays,
        private: isBookmark,
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _listBusy = false);
      _message(error.code == 'amber_rejected'
          ? 'The request was rejected in Amber.'
          : 'Could not complete the signer or device request. Check your list before retrying.');
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() => _listBusy = false);
      _message(
          'Could not complete the change. Check your list before retrying.');
      return;
    }
    if (!mounted) return;
    if (!interactions.isEngagementScopeCurrent(scope)) {
      setState(() => _listBusy = false);
      return;
    }

    setState(() {
      _listBusy = false;
      if (result == ListUpdateResult.published) {
        if (isBookmark) {
          _bookmarked = add;
        } else {
          _pinned = add;
        }
      }
    });

    _message(switch (result) {
      ListUpdateResult.published => isBookmark
          ? (add ? 'Bookmarked privately.' : 'Bookmark removed.')
          : (add ? 'Pinned to your profile.' : 'Unpinned.'),
      ListUpdateResult.noIdentity => 'Connect a key in Profile first.',
      ListUpdateResult.unknownState =>
        'Some relays did not respond, so your list was not changed.',
      ListUpdateResult.unreadable =>
        'Your existing list uses encryption MolStr cannot read yet, '
            'so it was not changed.',
      ListUpdateResult.rejected => 'No relay accepted the change.',
    });
  }

  String _recipientName() {
    final best = widget.profile?.bestName;
    if (best != null && best.isNotEmpty) return best;
    final npub = widget.event.authorNpub;
    if (npub.length <= 20) return npub;
    return '${npub.substring(0, 12)}…${npub.substring(npub.length - 6)}';
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _run(
    Future<int> Function(Interactions interactions) action,
    String success,
  ) async {
    if (_busy) return false;
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile to interact.');
      return false;
    }
    setState(() => _busy = true);
    try {
      final ok = await action(interactions);
      _message(
        ok > 0
            ? '$success on at least $ok relay${ok == 1 ? '' : 's'}.'
            : 'No relay accepted it.',
      );
      return ok > 0;
    } on PublishOutcomeUnknown {
      _message(
          'Could not confirm publication. Check the note before retrying.');
      return false;
    } catch (_) {
      _message('Could not sign or publish.');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _likeViewer(Interactions? interactions) {
    if (interactions == null) return null;
    final viewer = interactions.moderationViewer;
    if (viewer == null) return _myPubkey;
    if (viewer.loading ||
        interactions.identityService.isMutatingCredentials ||
        viewer.generation != interactions.identityService.mutationGeneration) {
      return null;
    }
    return viewer.pubkey;
  }

  Future<void> _like() async {
    if (_busy) return;
    final interactions = InteractionsScope.of(context);
    final viewer = _likeViewer(interactions);
    if ((interactions?.isLiked(widget.event.id, pubkey: viewer) ?? false) ||
        _hasObservedLike(interactions, viewer)) {
      _message('You already liked this note.');
      return;
    }
    final target = widget.event;
    final generation = interactions?.identityService.mutationGeneration;
    LikePublishResult? publication;
    final ok = await _run((i) async {
      final result = await i.likeWithResult(target);
      publication = result;
      return result.acceptedRelays;
    }, 'Liked');
    if (ok &&
        mounted &&
        widget.event.id == target.id &&
        interactions?.identityService.mutationGeneration == generation &&
        publication?.authorPubkey == _likeViewer(interactions)) {
      widget.onInteractionPublished?.call();
    }
  }

  Future<void> _openRepostOrQuote() async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile to interact.');
      return;
    }
    final alreadyReposted = interactions.isReposted(widget.event.id);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.repeat),
              title: Text(alreadyReposted ? 'Already reposted' : 'Repost'),
              subtitle: const Text('Share directly (kind 6)'),
              enabled: !alreadyReposted,
              onTap: () => Navigator.of(context).pop('repost'),
            ),
            ListTile(
              leading: const Icon(Icons.format_quote),
              title: const Text('Quote note'),
              subtitle: const Text('Public note quoting this post (NIP-18)'),
              onTap: () => Navigator.of(context).pop('quote'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'repost') {
      await _confirmAndRepost();
    } else if (choice == 'quote') {
      await _openQuoteDialog();
    }
  }

  Future<void> _confirmAndRepost() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Repost this note?'),
        content: const Text(
          'Your followers will see this note shared publicly from your key.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Repost'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final ok = await _run((i) => i.repost(widget.event), 'Reposted');
      if (ok && mounted) {
        widget.onInteractionPublished?.call();
      }
    }
  }

  Future<void> _openQuoteDialog() async {
    final controller = TextEditingController();
    final preview = widget.event.content.length > 140
        ? '${widget.event.content.substring(0, 140)}…'
        : widget.event.content;
    final commentary = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Quote note'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    hintText: 'Add your thoughts… #hashtags',
                  ),
                ),
                const SizedBox(height: 12),
                Text(preview, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Publish quote'),
          ),
        ],
      ),
    );
    // Deliberately not disposing here: the dialog's exit animation still
    // has the TextField attached; disposing mid-animation corrupts the
    // element tree and crashes with the framework's _dependents.isEmpty
    // assert (beta finding: quote red screen).
    if (commentary == null || commentary.isEmpty || !mounted) return;
    final ok = await _run((i) => i.quote(widget.event, commentary), 'Quoted');
    if (ok && mounted) {
      widget.onInteractionPublished?.call();
    }
  }

  void _openThread({int initialTab = 0}) {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ThreadPage(
          parent: widget.event,
          initialEngagement: _engagementFor(interactions),
          initialTab: initialTab,
          showReplyContext: widget.showReplyContext,
          parentProfile: widget.profile,
          interactions: interactions,
          loadImages: widget.loadImages,
          // Accepted replies are shared by event ID through the relay service,
          // including when this route was opened by tapping the note body.
          onReplySent: widget.onInteractionPublished,
        ),
      ),
    );
  }

  Future<void> _openZap() async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile to zap.');
      return;
    }
    final lud16 = widget.profile?.lud16;
    if (lud16 == null || lud16.trim().isEmpty) {
      _message('Author has no Lightning address.');
      return;
    }

    await showZapSheet(
      context: context,
      recipientName: _recipientName(),
      recipientLud16: lud16.trim(),
      recipientPubkeyHex: widget.event.pubkey,
      noteEvent: widget.event,
      relays: interactions.relays,
      identityService: interactions.identityService,
      relayService: interactions.relayService,
      torProxyService: interactions.torProxyService,
    );
  }

  Future<void> _openMoneroTip() async {
    final address = widget.profile?.moneroAddress;
    if (address == null || address.trim().isEmpty) {
      _message('Author has no Monero address.');
      return;
    }
    if (!isValidMoneroAddress(address)) {
      _message('Author Monero address looks invalid.');
      return;
    }
    final content = widget.event.content;
    final preview =
        content.length > 120 ? '${content.substring(0, 120)}…' : content;
    await showMoneroSheet(
      context: context,
      recipientName: _recipientName(),
      moneroAddress: address.trim(),
      notePreview: preview,
    );
  }

  Future<void> _openNjump(String path) async {
    await launchUrl(
      Uri.parse('https://njump.me/$path'),
      mode: LaunchMode.externalApplication,
    );
  }

  Widget _overflowMenu() => PopupMenuButton<String>(
        tooltip: 'More note actions',
        icon: const Icon(Icons.more_horiz, size: 20),
        onSelected: (action) async {
          switch (action) {
            case 'bookmark':
              await _toggleList(kBookmarkListKind);
            case 'pin':
              await _toggleList(kPinListKind);
            case 'npub':
              await Clipboard.setData(
                  ClipboardData(text: widget.event.authorNpub));
              if (mounted) _message('Author npub copied.');
            case 'note':
              await _openNjump(Nip19.encodeKey('note', widget.event.id));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
              value: 'bookmark',
              enabled: !_listBusy,
              child: ListTile(
                  leading: Icon(
                      _bookmarked ? Icons.bookmark : Icons.bookmark_border),
                  title: Text(_bookmarked
                      ? 'Remove bookmark'
                      : 'Bookmark privately (only you can see it)'))),
          const PopupMenuItem(
              value: 'note',
              child: ListTile(
                  leading: Icon(Icons.open_in_new),
                  title: Text('Open on njump.me'))),
          const PopupMenuItem(
              value: 'npub',
              child: ListTile(
                  leading: Icon(Icons.copy), title: Text('Copy author npub'))),
          if (_isOwnNote)
            PopupMenuItem(
                value: 'pin',
                enabled: !_listBusy,
                child: ListTile(
                    leading: Icon(
                        _pinned ? Icons.push_pin : Icons.push_pin_outlined),
                    title: Text(_pinned
                        ? 'Unpin from profile'
                        : 'Pin to profile (public)'))),
        ],
      );

  @override
  Widget build(BuildContext context) {
    if (widget.overflowOnly) return _overflowMenu();
    final interactions = InteractionsScope.of(context);
    final viewer = _likeViewer(interactions);
    final locallyLiked =
        interactions?.isLiked(widget.event.id, pubkey: viewer) ?? false;
    _observationInteractions = interactions;
    _observationScope = interactions?.engagementScope;
    _sharedEngagement = _observations?.read(_observationScope, widget.event.id);
    final engagement =
        reconcileEngagement(widget.engagement, _sharedEngagement);
    final authors = engagement?.likeAuthors;
    final liked = locallyLiked || _hasObservedLike(interactions, viewer);
    final reposted = interactions?.isReposted(widget.event.id) ?? false;
    final accent = Theme.of(context).colorScheme.primary;

    _replyViewer = viewer;
    _replyIdentity = interactions?.identityService;
    _replyIdentityGeneration = _replyIdentity?.mutationGeneration;
    _localReplyIds = viewer == null
        ? const <String>{}
        : (_acceptedReplies?.idsFor(viewer, widget.event.id) ??
            const <String>{});
    final observedReplyIds = engagement?.replyEventIds;
    final replyCount = engagement == null
        ? (_localReplyIds.isEmpty ? null : _localReplyIds.length)
        : (observedReplyIds != null
            ? engagement.replies +
                _localReplyIds.difference(observedReplyIds).length
            // Numeric-only callers cannot prove overlap. Show a conservative
            // lower bound rather than blindly adding a local scalar delta.
            : math.max(engagement.replies, _localReplyIds.length));
    final rawRepostCount = engagement?.reposts;
    final repostCount =
        reposted ? math.max(rawRepostCount ?? 0, 1) : rawRepostCount;
    final quoteCount = engagement?.quotes;
    // Exact membership reconciles the local accepted like even on the FIRST
    // count response, and does not mistake someone else's like for ours.
    final rawLikeCount = engagement != null
        ? (authors != null
            ? engagement.likes +
                (locallyLiked && viewer != null && !authors.contains(viewer)
                    ? 1
                    : 0)
            : engagement.likes)
        : null;
    final likeCount = liked ? math.max(rawLikeCount ?? 0, 1) : rawLikeCount;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ActionCountButton(
            tooltip: 'Replies & interactions (observed on your relays)',
            icon: Icons.chat_bubble_outline,
            count: replyCount,
            onTap: widget.inThread
                ? () => DefaultTabController.maybeOf(context)?.animateTo(0)
                : () => _openThread(),
          ),
          _ActionCountButton(
            tooltip: 'Repost or quote (observed on your relays)',
            icon: Icons.repeat,
            count: repostCount,
            color: reposted ? accent : null,
            onTap: _busy ? null : _openRepostOrQuote,
          ),
          _ActionCountButton(
            tooltip: 'Quotes (observed on your relays)',
            icon: Icons.format_quote,
            count: quoteCount,
            onTap: widget.inThread
                ? () => DefaultTabController.maybeOf(context)?.animateTo(3)
                : () => _openThread(initialTab: 3),
          ),
          _ActionCountButton(
            tooltip: liked
                ? 'Liked (observed on your relays)'
                : 'Like (observed on your relays)',
            icon: liked ? Icons.favorite : Icons.favorite_border,
            count: likeCount,
            color: liked ? accent : null,
            onTap: _busy ? null : _like,
          ),
          _ActionCountButton(
            tooltip: 'Zap with Bitcoin Lightning (manual external wallet)',
            icon: Icons.bolt,
            onTap: _busy ? null : _openZap,
          ),
          VerifiedZapButton(target: widget.event),
          IconButton(
            tooltip: 'Tip with Monero (private)',
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(6),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: const Icon(Icons.shield_outlined, size: 19),
            onPressed: _openMoneroTip,
          ),
          if (widget.showOverflow) _overflowMenu(),
        ],
      ),
    );
  }
}

class _ActionCountButton extends StatelessWidget {
  const _ActionCountButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.count,
    this.color,
  });

  final String tooltip;
  final IconData icon;
  final int? count;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final textStyle = tabularStyle(
      Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
    );
    final text = count != null ? '$count' : null;

    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              if (text != null) ...[
                const SizedBox(width: 4),
                Text(text, style: textStyle),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
