import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/live_subscription.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/reply_spam.dart';
import '../../core/nostr/unread_inbox.dart';
import '../../ui/render/note_card.dart';
import '../../ui/render/thread_page.dart';
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/molstr_avatar.dart';
import '../profile/user_profile_page.dart';
import '../../core/navigation/molstr_tab.dart';

/// Returns the last 'e' tag reference of [event] (the note it references),
/// or null if there is none.
String? _notificationTargetId(NostrEvent event) {
  for (final tag in event.tags.reversed) {
    if (tag.length >= 2 && tag.first == 'e') {
      return tag[1];
    }
  }
  return null;
}

/// Resolves the note that a notification should open in Thread &
/// Interactions.
///
/// Day-3 beta #2: a kind-1 reply notification must open the ORIGINAL note
/// with the reply shown beneath it, not the reply alone. We resolve the
/// parent note first and fall back to the reply itself when the relays do
/// not carry the parent. For other kinds (like, zap, repost) we open the
/// referenced note as before.
Future<NostrEvent?> resolveNotificationTarget(
  NostrEvent event, {
  required RelayService relayService,
  required List<String> relays,
}) async {
  if (event.kind == 1) {
    final parentId = directReplyTarget(event.tags);
    if (parentId != null) {
      try {
        final parentQuery = await relayService.queryEvents(
          {
            'ids': [parentId],
            'limit': 1,
          },
          relays,
        );
        return parentQuery.events
                .where((note) => note.id == parentId)
                .firstOrNull ??
            event;
      } catch (_) {
        // The already-verified notification remains usable when its parent is
        // unavailable. Never turn a known mention/reply into an empty route.
        return event;
      }
    }
    return event;
  }

  final targetId = _notificationTargetId(event);
  if (targetId == null) return null;

  final query = await relayService.queryEvents(
    {
      'ids': [targetId],
      'limit': 1,
    },
    relays,
  );
  return query.events.where((note) => note.id == targetId).firstOrNull;
}

/// Kind 3 is a replaceable contact list, not a follow event. Show at most
/// one observed list per author; the filtered relay query cannot prove when
/// a follow began or whether a newer list omitted us.
List<NostrEvent> collapseNotifications(Iterable<NostrEvent> input, String me) {
  final byId = <String, NostrEvent>{};
  final contacts = <String, NostrEvent>{};
  for (final event in input) {
    if (event.pubkey == me || event.kind == 9735) continue;
    if (event.kind == 3) {
      final previous = contacts[event.pubkey];
      if (previous == null ||
          event.createdAt > previous.createdAt ||
          (event.createdAt == previous.createdAt &&
              event.id.compareTo(previous.id) < 0)) {
        contacts[event.pubkey] = event;
      }
    } else {
      byId[event.id] = event;
    }
  }
  return [...byId.values, ...contacts.values]..sort((a, b) {
      final order = b.createdAt.compareTo(a.createdAt);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
}

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({
    super.key,
    required this.relayService,
    required this.relays,
    required this.pubkey,
    required this.loadImages,
    this.active = true,
  });

  final RelayService relayService;
  final List<String> relays;
  final String? pubkey;
  final bool loadImages;

  /// History follows view activation; live activity remains independent.
  final bool active;

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  List<NostrEvent> _events = const [];
  Map<String, ProfileMetadata> _profiles = const {};
  bool _loading = false;
  bool _failed = false;
  bool _hideLikelySpam = true;
  int _loadGeneration = 0;
  int _contextGeneration = 0;
  bool _reloadPending = false;
  static const _maxEvents = 100;

  LiveSubscription? _live;
  Timer? _debounce;

  static bool _isSpamNotification(NostrEvent event) =>
      event.kind == 1 && isLikelyReplySpam(event.content);

  @override
  void initState() {
    super.initState();
    _scheduleVisibleLoad();
    _startLive();
  }

  @override
  void didUpdateWidget(covariant NotificationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pubkey == widget.pubkey &&
        listEquals(oldWidget.relays, widget.relays) &&
        identical(oldWidget.relayService, widget.relayService)) {
      if (!widget.active) {
        _debounce?.cancel();
        _debounce = null;
        _reloadPending = false;
      } else if (!oldWidget.active) {
        // Opening the tab is a read request, including after a failed load.
        // An already-pending load can satisfy it without a duplicate query.
        _scheduleVisibleLoad();
      }
      return;
    }
    // Do not borrow another account's list, pending request or live callback.
    _contextGeneration++;
    _loadGeneration++;
    _debounce?.cancel();
    _debounce = null;
    _live?.close();
    _live = null;
    _events = const [];
    _profiles = const {};
    _loading = false;
    _failed = false;
    _reloadPending = false;
    _startLive();
    _scheduleVisibleLoad();
  }

  void _scheduleVisibleLoad() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && !_loading) _load();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _live?.close();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  void _startLive() {
    final me = widget.pubkey;
    if (me == null || widget.relays.isEmpty) {
      return;
    }

    final contextGeneration = _contextGeneration;
    _live?.close();
    _live = LiveSubscription(
      relays: widget.relays,
      filter: notificationLiveFilter(me),
      onEvent: (event, _) {
        if (!mounted ||
            contextGeneration != _contextGeneration ||
            !_isForViewer(event, me)) {
          return;
        }
        // LiveSubscription already performs canonical verification and routing
        // fencing. Show that received event before emitting its unread alert;
        // another relay query may be slower, empty or unavailable.
        setState(() {
          _events = _mergeEvents([event], me);
        });
        if (event.kind != 3 &&
            event.kind != 9735 &&
            !_isSpamNotification(event) &&
            event.pubkey != me &&
            UnreadInbox.instance.activeDestination !=
                MolStrTab.notifications.index) {
          UnreadInbox.instance.incrementNotifications(me);
        }
        _scheduleReload();
      },
    )..start();
  }

  void _scheduleReload() {
    // Hidden tabs retain verified live rows/unread, but defer history and
    // profile queries until the user selects Notifications.
    if (!widget.active) return;
    // Fixed trailing window: a continuous burst must not postpone all reloads.
    if (_debounce?.isActive ?? false) return;
    _debounce = Timer(const Duration(seconds: 2), () {
      if (mounted && widget.active) {
        _load();
      }
    });
  }

  static bool _isForViewer(NostrEvent event, String pubkey) =>
      const {1, 3, 6, 7, 1018}.contains(event.kind) &&
      event.tags.any((tag) =>
          tag.length >= 2 && tag[0] == 'p' && tag[1] == pubkey.toLowerCase());

  List<NostrEvent> _mergeEvents(Iterable<NostrEvent> incoming, String pubkey) =>
      collapseNotifications(
        [..._events, ...incoming].where((event) => _isForViewer(event, pubkey)),
        pubkey,
      ).take(_maxEvents).toList(growable: false);

  Future<void> _load() async {
    final pubkey = widget.pubkey;
    if (pubkey == null || widget.relays.isEmpty) return;
    if (_loading) {
      _reloadPending = true;
      return;
    }

    final generation = ++_loadGeneration;
    bool current() => mounted && generation == _loadGeneration;
    setState(() {
      _loading = true;
      _failed = false;
    });

    var loaded = false;
    try {
      final query = await widget.relayService.queryEvents(
        {
          'kinds': [1, 3, 6, 7, 1018],
          '#p': [pubkey],
          'limit': _maxEvents,
        },
        widget.relays,
      );
      if (!current()) return;

      // These event kinds are observations, not a complete remote snapshot.
      // An empty/failing response cannot retract events already received live.
      final events = _mergeEvents(query.events, pubkey);
      loaded = true;
      setState(() {
        _events = events;
        _failed = !query.reachedRelay;
      });

      final authors = events.map((event) => event.pubkey).toSet().take(50);
      if (authors.isEmpty) return;
      final metadata = await widget.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': authors.toList()
        },
        widget.relays,
      );
      if (!current()) return;

      final bestProfileEvents = <String, NostrEvent>{};
      final profiles = <String, ProfileMetadata>{..._profiles};
      for (final event in metadata.events) {
        if (event.kind != 0) continue;
        final currentBest = bestProfileEvents[event.pubkey];
        if (currentBest != null &&
            !isPreferredReplaceableEvent(event, currentBest)) {
          continue;
        }
        final profile = ProfileMetadata.fromKind0(event);
        if (profile != null) {
          bestProfileEvents[event.pubkey] = event;
          profiles[profile.pubkey] = profile;
        }
      }
      setState(() => _profiles = profiles);
    } catch (_) {
      // Profile enrichment failing must not hide the activity itself.
      if (current() && !loaded) setState(() => _failed = true);
    } finally {
      if (current()) {
        setState(() => _loading = false);
        if (_reloadPending) {
          _reloadPending = false;
          if (widget.active) unawaited(_load());
        }
      }
    }
  }

  String _label(NostrEvent event) {
    return switch (event.kind) {
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'q') =>
        'quoted your note',
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'e') =>
        'replied to your note',
      1 => 'mentioned you',
      3 => 'listed you in a contact list',
      6 => 'reposted your note',
      7 => 'liked your note',
      1018 => 'voted on your poll',
      _ => 'interacted with you',
    };
  }

  Future<void> _open(NostrEvent event) async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) {
      return;
    }

    if (event.kind == 3) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => UserProfilePage(
            pubkey: event.pubkey,
            interactions: interactions,
            loadImages: widget.loadImages,
          ),
        ),
      );
      return;
    }

    // Day-3 beta #2: tapping a reply notification must show the ORIGINAL
    // note with the reply beneath it in Thread & Interactions, not the
    // reply alone. The resolver returns the parent note when available and
    // falls back to the reply itself.
    final scope = interactions.engagementScope;
    NostrEvent? note;
    try {
      note = await resolveNotificationTarget(
        event,
        relayService: widget.relayService,
        relays: widget.relays,
      );
    } catch (_) {
      _message('Could not load the referenced note. Try again.');
      return;
    }
    if (!mounted || !interactions.isEngagementScopeCurrent(scope)) return;

    if (note == null) {
      _message('Original note was not found on your relays.');
      return;
    }

    if (!mounted) {
      return;
    }

    final target = note;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ThreadPage(
          parent: target,
          parentProfile: _profiles[target.pubkey],
          interactions: interactions,
          loadImages: widget.loadImages,
        ),
      ),
    );
  }

  IconData _iconFor(NostrEvent event) {
    return switch (event.kind) {
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'q') =>
        Icons.format_quote,
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'e') =>
        Icons.chat_bubble_outline,
      1 => Icons.alternate_email,
      3 => Icons.person_add_outlined,
      6 => Icons.repeat,
      7 => Icons.favorite_border,
      1018 => Icons.how_to_vote_outlined,
      9735 => Icons.bolt,
      _ => Icons.notifications_none,
    };
  }

  Color _iconColorFor(NostrEvent event, AppDesignTokens tokens) {
    return switch (event.kind) {
      9735 => tokens.statusWarning,
      7 => tokens.accentPrimary,
      3 => tokens.statusSecure,
      _ => tokens.textMuted,
    };
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    if (widget.pubkey == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Connect a key to see notifications.',
            style: textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final spamCount = _events.where(_isSpamNotification).length;
    final visibleEvents = _hideLikelySpam
        ? _events.where((e) => !_isSpamNotification(e)).toList(growable: false)
        : _events;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Notifications observed on your selected relays. '
                      'Zap notifications are temporarily unavailable.',
                      style: textTheme.bodySmall
                          ?.copyWith(color: tokens.textMuted),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _loading ? null : _load,
                    icon: _loading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                    label: Text(_loading ? 'Loading…' : 'Load'),
                  ),
                ],
              ),
              if (_failed && visibleEvents.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text(
                    'Refresh failed. Showing previously received activity.'),
              ],
              if (spamCount > 0) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: const Text('Hide likely spam'),
                      selected: _hideLikelySpam,
                      onSelected: (selected) {
                        setState(() => _hideLikelySpam = selected);
                      },
                    ),
                    Text(
                      _hideLikelySpam
                          ? '$spamCount hidden · tap to show all'
                          : 'Showing all ($spamCount flagged)',
                      style: textTheme.bodySmall
                          ?.copyWith(color: tokens.textMuted),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _failed && visibleEvents.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No relay responded.',
                      style: textTheme.bodyMedium
                          ?.copyWith(color: tokens.textMuted),
                    ),
                  ),
                )
              : visibleEvents.isEmpty && !_loading
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.notifications_none,
                                size: 44, color: tokens.textMuted),
                            const SizedBox(height: 10),
                            Text(
                              spamCount > 0 && _hideLikelySpam
                                  ? 'Only likely spam notifications found'
                                  : 'No notifications yet',
                              style: textTheme.titleMedium,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              spamCount > 0 && _hideLikelySpam
                                  ? '$spamCount spam notification(s) hidden above.'
                                  : 'Replies, likes, and reposts from your '
                                      'selected relays appear here.',
                              style: textTheme.bodySmall
                                  ?.copyWith(color: tokens.textMuted),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: visibleEvents.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final event = visibleEvents[index];
                        final profile = _profiles[event.pubkey];
                        final name =
                            profile?.bestName ?? shortNpub(event.authorNpub);

                        return InkWell(
                          onTap: () => _open(event),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                MolStrAvatar(
                                  name: name,
                                  picture: profile?.picture,
                                  loadImages: widget.loadImages,
                                  radius: 18,
                                ),
                                const SizedBox(width: 10),
                                Icon(
                                  _iconFor(event),
                                  size: 16,
                                  color: _iconColorFor(event, tokens),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text.rich(
                                    TextSpan(
                                      style: textTheme.bodyMedium,
                                      children: [
                                        TextSpan(
                                          text: name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        TextSpan(
                                          text: ' ${_label(event)}',
                                          style: tabularStyle(
                                            textTheme.bodyMedium,
                                          ),
                                        ),
                                      ],
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  formatTimestamp(event.createdAt),
                                  style: tabularStyle(
                                    tokens.mono.copyWith(
                                      fontSize: 11,
                                      color: tokens.textMuted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
