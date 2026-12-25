import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_lists.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../features/profile/user_profile_page.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_avatar.dart';
import '../widgets/nip05_badge.dart';
import '../widgets/wot_badge.dart';
import 'note_actions.dart';
import 'note_text.dart';
import 'thread_page.dart';
import '../../core/nostr/note_pow.dart';

String formatTimestamp(int unixSeconds) {
  final created = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
  final diff = DateTime.now().difference(created);
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}

String shortNpub(String npub) => npub.length <= 20
    ? npub
    : '${npub.substring(0, 12)}…${npub.substring(npub.length - 6)}';

String relayProvenance(Set<String>? urls) {
  if (urls == null || urls.isEmpty) return '';
  final hosts = urls.map((u) => Uri.tryParse(u)?.host ?? u).toList()..sort();
  return hosts.length == 1
      ? 'via ${hosts.first}'
      : 'via ${hosts.first} +${hosts.length - 1}';
}

class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.event,
    required this.profile,
    required this.provenance,
    required this.loadImages,
    this.engagement,
    this.inThread = false,
    this.onInteractionPublished,
    this.showReplyContext = false,
  });

  final NostrEvent event;
  final ProfileMetadata? profile;
  final String provenance;
  final bool loadImages;
  final NoteEngagement? engagement;
  final bool inThread;
  final VoidCallback? onInteractionPublished;
  final bool showReplyContext;

  void _openAuthor(BuildContext context) {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => UserProfilePage(
          pubkey: event.pubkey,
          interactions: interactions,
          loadImages: loadImages,
        ),
      ),
    );
  }

  void _openThread(BuildContext context) {
    if (inThread) return;
    final interactions = InteractionsScope.of(context);
    if (interactions == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ThreadPage(
          parent: event,
          initialEngagement: engagement,
          showReplyContext: showReplyContext,
          parentProfile: profile,
          interactions: interactions,
          loadImages: loadImages,
        ),
      ),
    );
  }

  Future<void> _copy(BuildContext context, String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(label)));
  }

  /// Desktop ergonomics: right-click (or long-press where nothing is
  /// selectable) opens a context menu with privacy-safe copy actions.
  Future<void> _showContextMenu(
    BuildContext context,
    Offset position,
  ) async {
    final npub = event.authorNpub;
    final noteId = Nip19.encodeKey('note', event.id);
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;

    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        overlay?.size.width ?? position.dx,
        overlay?.size.height ?? position.dy,
      ),
      items: [
        const PopupMenuItem(
          value: 'noteId',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.tag, size: 18),
            title: Text('Copy note ID (note1…)'),
          ),
        ),
        const PopupMenuItem(
          value: 'npub',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.fingerprint, size: 18),
            title: Text('Copy author npub'),
          ),
        ),
        const PopupMenuItem(
          value: 'json',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.data_object, size: 18),
            title: Text('View raw JSON'),
          ),
        ),
        const PopupMenuItem(
          value: 'njump',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.open_in_new, size: 18),
            title: Text('Open on njump.me'),
          ),
        ),
      ],
    );
    if (selected == null || !context.mounted) return;

    switch (selected) {
      case 'noteId':
        await _copy(context, noteId, 'Note ID copied.');
      case 'npub':
        await _copy(context, npub, 'Author npub copied.');
      case 'json':
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Raw event JSON'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 560,
                maxHeight: 420,
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(event.toJson()),
                  style: context.tokens.mono.copyWith(
                    fontSize: 12,
                    color: Theme.of(dialogContext).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Close'),
              ),
              FilledButton(
                onPressed: () {
                  Clipboard.setData(
                    ClipboardData(
                      text: const JsonEncoder.withIndent('  ')
                          .convert(event.toJson()),
                    ),
                  );
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('Copy JSON'),
              ),
            ],
          ),
        );
      case 'njump':
        launchUrl(
          Uri.parse('https://njump.me/$noteId'),
          mode: LaunchMode.externalApplication,
        );
    }
  }

  Widget _quoteButton() {
    return OutlinedButton.icon(
      onPressed: () {
        final noteId = Nip19.encodeKey('note', event.quotedEventId!);
        launchUrl(
          Uri.parse('https://njump.me/$noteId'),
          mode: LaunchMode.externalApplication,
        );
      },
      icon: const Icon(Icons.format_quote, size: 16),
      label: const Text('Quoted note · Open on njump.me'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final npub = event.authorNpub;
    final bestName = profile?.bestName ?? shortNpub(npub);
    final difficulty = powDifficultyFromTags(event.tags);
    final wotScore =
        InteractionsScope.of(context)?.wotSnapshot?.scoreFor(event.pubkey);

    final card = GestureDetector(
      onSecondaryTapUp: (details) =>
          _showContextMenu(context, details.globalPosition),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: inThread ? null : () => _openThread(context),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      onTap: () => _openAuthor(context),
                      borderRadius: BorderRadius.circular(100),
                      child: MolStrAvatar(
                        name: bestName,
                        picture: profile?.picture,
                        loadImages: loadImages,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: InkWell(
                        onTap: () => _openAuthor(context),
                        borderRadius: BorderRadius.circular(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              bestName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (bestName != shortNpub(npub))
                              Text(
                                shortNpub(npub),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.mono.copyWith(
                                  fontSize: 11.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            if (profile?.nip05 != null)
                              Nip05Badge(
                                identifier: profile!.nip05!,
                                pubkey: event.pubkey,
                              ),
                            if (wotScore != null &&
                                wotScore.compactLabel != null) ...[
                              const SizedBox(height: 3),
                              WotBadge(score: wotScore),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // Timestamp deliberately quiet (beta redesign #5):
                    // small, monospace, muted.
                    Text(
                      formatTimestamp(event.createdAt),
                      style: tabularStyle(
                        tokens.mono.copyWith(
                          fontSize: 11,
                          color: tokens.textMuted,
                        ),
                      ),
                    ),
                    if (event.kind == 1)
                      NoteActionBar(
                        event: event,
                        profile: profile,
                        loadImages: loadImages,
                        overflowOnly: true,
                      )
                    else
                      IconButton(
                        tooltip: 'Copy author npub',
                        onPressed: () =>
                            _copy(context, npub, 'Author npub copied.'),
                        icon: const Icon(Icons.copy, size: 16),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (event.contentWarning != null)
                  _ContentWarningGate(
                    reason: event.contentWarning!,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _ExpandableNoteText(
                          key: ValueKey(event.id),
                          content: event.content,
                          loadImages: loadImages,
                          initiallyExpanded: inThread,
                        ),
                        if (event.quotedEventId != null) ...[
                          const SizedBox(height: 8),
                          _quoteButton(),
                        ],
                      ],
                    ),
                  )
                else ...[
                  _ExpandableNoteText(
                    key: ValueKey(event.id),
                    content: event.content,
                    loadImages: loadImages,
                    initiallyExpanded: inThread,
                  ),
                  if (event.quotedEventId != null) ...[
                    const SizedBox(height: 8),
                    _quoteButton(),
                  ],
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          size: 13,
                          color: tokens.statusSecure,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'signature verified',
                          style: textTheme.labelSmall?.copyWith(
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                    if (provenance.isNotEmpty)
                      Text(
                        provenance,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall
                            ?.copyWith(color: tokens.textMuted),
                      ),
                    if (difficulty != null)
                      Tooltip(
                        message: 'Proof of work: $difficulty bits (NIP-13)',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.speed,
                                size: 13, color: tokens.textMuted),
                            const SizedBox(width: 3),
                            Text(
                              '$difficulty',
                              style: tabularStyle(
                                textTheme.labelSmall?.copyWith(
                                  color: tokens.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                if (event.kind == 1)
                  NoteActionBar(
                    showOverflow: false,
                    event: event,
                    profile: profile,
                    loadImages: loadImages,
                    engagement: engagement,
                    inThread: inThread,
                    onInteractionPublished: onInteractionPublished,
                    showReplyContext: showReplyContext,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return _ModerationGate(event: event, inThread: inThread, child: card);
  }
}

class _ModerationGate extends StatelessWidget {
  const _ModerationGate(
      {required this.event, required this.inThread, required this.child});
  final bool inThread;

  Widget hidden(String message) => inThread
      ? Padding(padding: const EdgeInsets.all(16), child: Text(message))
      : const SizedBox.shrink();
  final NostrEvent event;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) return child;
    final prefs = interactions.preferences;
    final hasModeration = prefs.getKeys().any((key) =>
        (key.startsWith('molstr.blocks.v1.') ||
            key.startsWith('molstr.lists.v1.10000.')) &&
        (prefs.getStringList(key)?.isNotEmpty ?? false));
    if (!hasModeration) return child;
    Widget forViewer(String? pubkey) {
      if (pubkey == null) return child;
      final lists = NostrListService(
        identityService: interactions.identityService,
        relayService: interactions.relayService,
        preferences: prefs,
      );
      final blocked =
          prefs.getStringList('molstr.blocks.v1.$pubkey') ?? const <String>[];
      if (blocked.contains(event.pubkey) ||
          lists
              .cachedIds(pubkey, kMuteListKind, tagName: 'p')
              .contains(event.pubkey) ||
          lists.cachedIds(pubkey, kMuteListKind).contains(event.id)) {
        return hidden('Note hidden by your moderation settings.');
      }
      return child;
    }

    final viewer = interactions.moderationViewer;
    if (viewer != null) {
      // Never replace all cards with zero-height widgets for a fresh storage
      // Future on every scope rebuild. The shell already resolved this identity.
      // Fail closed during an account transition; never borrow another viewer.
      if (viewer.loading ||
          interactions.identityService.isMutatingCredentials ||
          viewer.generation !=
              interactions.identityService.mutationGeneration) {
        return hidden(
            'Note hidden while the active account is being resolved.');
      }
      return forViewer(viewer.pubkey);
    }

    // Standalone/legacy scopes without a shell snapshot still fail closed
    // while resolving identity. Production feed scopes use the sync path above.
    return FutureBuilder<Identity?>(
      future: interactions.identityService.currentIdentity(),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError) {
          return hidden(
              'Note hidden while the active account is being resolved.');
        }
        return forViewer(snapshot.data?.pubkey);
      },
    );
  }
}

/// NIP-36 (Group E4): hides warned content behind an explicit Show tap.
/// Reader safety, not censorship — the note itself is verified and present.
class _ContentWarningGate extends StatefulWidget {
  const _ContentWarningGate({required this.reason, required this.child});

  final String reason;
  final Widget child;

  @override
  State<_ContentWarningGate> createState() => _ContentWarningGateState();
}

class _ContentWarningGateState extends State<_ContentWarningGate> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;

    if (_revealed) {
      return widget.child;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.borderSubtle),
        color: tokens.surfaceCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: tokens.statusWarning,
              ),
              const SizedBox(width: 8),
              Text('Content warning', style: textTheme.titleSmall),
            ],
          ),
          if (widget.reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              widget.reason,
              style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: () => setState(() => _revealed = true),
            icon: const Icon(Icons.visibility_outlined, size: 16),
            label: const Text('Show'),
          ),
        ],
      ),
    );
  }
}

/// Keeps long notes manageable in feeds without truncating the underlying event.
class _ExpandableNoteText extends StatefulWidget {
  const _ExpandableNoteText(
      {super.key,
      required this.content,
      required this.loadImages,
      required this.initiallyExpanded});
  final String content;
  final bool loadImages;
  final bool initiallyExpanded;

  @override
  State<_ExpandableNoteText> createState() => _ExpandableNoteTextState();
}

class _ExpandableNoteTextState extends State<_ExpandableNoteText> {
  static const _maxCharacters = 500;
  static const _maxLines = 8;
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final characters = widget.content.characters;
    final lines = widget.content.split('\n');
    final tooLong =
        characters.length > _maxCharacters || lines.length > _maxLines;
    final previewLines = lines.take(_maxLines).join('\n');
    final preview =
        previewLines.characters.take(_maxCharacters).toString().trimRight();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        NoteText(
            content: tooLong && !_expanded ? '$preview…' : widget.content,
            loadImages: widget.loadImages),
        if (tooLong)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? 'Read less' : 'Read more'),
          ),
      ],
    );
  }
}

/// Compact, tappable receipt attribution; the embedded request names a sender,
/// but it does not independently prove a Lightning payment was settled.
class ZapSenderAvatars extends StatelessWidget {
  const ZapSenderAvatars(
      {super.key,
      required this.senders,
      required this.recipient,
      required this.loadImages});
  final List<ZapSenderInfo> senders;
  final String recipient;
  final bool loadImages;

  @override
  Widget build(BuildContext context) {
    final shown = senders.take(4).toList();
    final interactions = InteractionsScope.of(context);
    return ActionChip(
      tooltip: 'View observed zap senders',
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      avatar: const Icon(Icons.bolt, size: 16),
      label: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
            width: 24 + (shown.length - 1) * 16.0,
            height: 24,
            child: Stack(children: [
              for (var i = 0; i < shown.length; i++)
                Positioned(
                    left: i * 16.0,
                    child: MolStrAvatar(
                        name: shown[i].name,
                        picture: shown[i].picture,
                        loadImages: loadImages,
                        radius: 12))
            ])),
        const SizedBox(width: 6),
        Text('${senders.length}',
            style: Theme.of(context).textTheme.labelSmall),
      ]),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
            child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.6,
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Observed zaps to $recipient',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(sheetContext).textTheme.titleMedium)),
            Expanded(
                child: ListView.builder(
                    itemCount: senders.length,
                    itemBuilder: (context, index) {
                      final sender = senders[index];
                      return ListTile(
                        leading: MolStrAvatar(
                            name: sender.name,
                            picture: sender.picture,
                            loadImages: loadImages),
                        title: Text(sender.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            '${formatSats(sender.sats)} sats · zap request'),
                        onTap: interactions == null
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                        builder: (_) => UserProfilePage(
                                            pubkey: sender.pubkey,
                                            interactions: interactions,
                                            loadImages: loadImages)));
                              },
                      );
                    })),
          ]),
        )),
      ),
    );
  }
}
