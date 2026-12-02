import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/live_subscription.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/unread_inbox.dart';
import '../../ui/render/note_card.dart';
import '../../ui/render/thread_page.dart';
import '../../ui/widgets/molstr_avatar.dart';
import '../profile/user_profile_page.dart';
import '../../core/navigation/molstr_tab.dart';

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({
    super.key,
    required this.relayService,
    required this.relays,
    required this.pubkey,
    required this.loadImages,
  });

  final RelayService relayService;
  final List<String> relays;
  final String? pubkey;
  final bool loadImages;

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  List<NostrEvent> _events = const [];
  Map<String, ProfileMetadata> _profiles = const {};
  bool _loading = false;
  bool _failed = false;

  LiveSubscription? _live;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _load();
      }
    });
    _startLive();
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

    _live?.close();
    _live = LiveSubscription(
      relays: widget.relays,
      filter: notificationLiveFilter(me),
      onEvent: (event, _) {
        if (event.pubkey != me &&
            UnreadInbox.instance.activeDestination !=
                MolStrTab.notifications.index) {
          UnreadInbox.instance.incrementNotifications(me);
        }
        _scheduleReload();
      },
    )..start();
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        _load();
      }
    });
  }

  Future<void> _load() async {
    final pubkey = widget.pubkey;
    if (pubkey == null || widget.relays.isEmpty) {
      return;
    }

    setState(() {
      _loading = true;
      _failed = false;
    });

    final query = await widget.relayService.queryEvents(
      {
        'kinds': [1, 3, 6, 7, 9735, 1018],
        '#p': [pubkey],
        'limit': 100,
      },
      widget.relays,
    );

    final events = query.events
        .where((event) => event.pubkey != pubkey)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final profiles = <String, ProfileMetadata>{};
    final authors = events.map((event) => event.pubkey).toSet().take(50);

    if (authors.isNotEmpty) {
      final metadata = await widget.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': authors.toList(),
        },
        widget.relays,
      );
      for (final event in metadata.events) {
        final profile = ProfileMetadata.fromKind0(event);
        if (profile != null) {
          profiles[profile.pubkey] = profile;
        }
      }
    }

    if (!mounted) {
      return;
    }

    setState(() {
      _events = events;
      _profiles = profiles;
      _loading = false;
      _failed = !query.reachedRelay;
    });
  }

  String _label(NostrEvent event) {
    return switch (event.kind) {
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'q') =>
        'quoted your note',
      1 when event.tags.any((tag) => tag.isNotEmpty && tag.first == 'e') =>
        'replied to your note',
      1 => 'mentioned you',
      3 => 'followed you',
      6 => 'reposted your note',
      7 => 'liked your note',
      1018 => 'voted on your poll',
      9735 => 'zapped you ${parseZapReceiptAmountMsats(event) ~/ 1000} sats',
      _ => 'interacted with you',
    };
  }

  String? _targetId(NostrEvent event) {
    for (final tag in event.tags.reversed) {
      if (tag.length >= 2 && tag.first == 'e') {
        return tag[1];
      }
    }
    return null;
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

    NostrEvent? target;

    if (event.kind == 1) {
      target = event;
    } else {
      final targetId = _targetId(event);
      if (targetId == null) {
        return;
      }

      final query = await widget.relayService.queryEvents(
        {
          'ids': [targetId],
          'limit': 1,
        },
        widget.relays,
      );

      if (query.events.isNotEmpty) {
        target = query.events.first;
      }
    }

    final note = target;
    if (note == null) {
      _message('Original note was not found on your relays.');
      return;
    }

    if (!mounted) {
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ThreadPage(
          parent: note,
          parentProfile: _profiles[note.pubkey],
          interactions: interactions,
          loadImages: widget.loadImages,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pubkey == null) {
      return const Center(
        child: Text('Connect a key to see notifications.'),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Notifications observed on your selected relays.',
                ),
              ),
              FilledButton.icon(
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh),
                label: Text(_loading ? 'Loading…' : 'Load'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _failed
              ? const Center(child: Text('No relay responded.'))
              : ListView.separated(
                  itemCount: _events.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final event = _events[index];
                    final profile = _profiles[event.pubkey];
                    final name =
                        profile?.bestName ?? shortNpub(event.authorNpub);

                    return ListTile(
                      leading: MolStrAvatar(
                        name: name,
                        picture: profile?.picture,
                        loadImages: widget.loadImages,
                      ),
                      title: Text('$name ${_label(event)}'),
                      subtitle: Text(formatTimestamp(event.createdAt)),
                      onTap: () => _open(event),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
