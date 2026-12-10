import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/note_engagement.dart';
import '../../core/nostr/poll_results.dart';
import '../../features/profile/user_profile_page.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_avatar.dart';
import '../widgets/nip05_badge.dart';
import 'note_text.dart';
import 'note_actions.dart';
import 'note_card.dart' show formatTimestamp, shortNpub;

class PollCard extends StatefulWidget {
  const PollCard({
    super.key,
    required this.poll,
    required this.profile,
    required this.provenance,
    required this.loadImages,
    this.engagement,
    this.inThread = false,
    this.onInteractionPublished,
  });

  final PollData poll;
  final ProfileMetadata? profile;
  final String provenance;
  final bool loadImages;
  final NoteEngagement? engagement;
  final bool inThread;
  final VoidCallback? onInteractionPublished;

  @override
  State<PollCard> createState() => _PollCardState();
}

class _PollCardState extends State<PollCard> {
  PollResults? _results;
  Map<String, ProfileMetadata> _profiles = const {};
  bool _loading = true;
  bool _voting = false;
  bool _started = false;
  bool _changingVote = false;
  Set<String>? _locallyPublishedVote;
  final Set<String> _selected = {};

  PollData get poll => widget.poll;

  bool get _closed =>
      poll.endsAt != null &&
      DateTime.now().millisecondsSinceEpoch ~/ 1000 > poll.endsAt!;

  Set<String> get _previousVote =>
      _locallyPublishedVote ?? _results?.myResponses.toSet() ?? const {};

  bool get _voted => _previousVote.isNotEmpty;

  String _describeResponse(List<String> responses) {
    if (responses.isEmpty) return 'chose nothing';
    final byIndex = {
      for (final o in poll.options) '${o.index}': o.label,
    };
    final readable =
        responses.map((code) => byIndex[code] ?? 'option $code').join(', ');
    return 'Voted: $readable';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadResults();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  Future<void> _loadResults() async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    final me = await interactions.identityService.currentIdentity();
    final results = await interactions.relayService.fetchPollResults(
      poll.event.id,
      interactions.relays,
      myPubkey: me?.pubkey,
    );

    final profiles = <String, ProfileMetadata>{};
    final authors = results.voters.map((voter) => voter.pubkey).take(30);
    if (results.available && authors.isNotEmpty) {
      final query = await interactions.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': authors.toList(),
        },
        interactions.relays,
      );
      for (final event in query.events) {
        final profile = ProfileMetadata.fromKind0(event);
        if (profile == null) continue;
        final existing = profiles[profile.pubkey];
        if (existing == null || profile.createdAt > existing.createdAt) {
          profiles[profile.pubkey] = profile;
        }
      }
    }

    if (!mounted) return;
    setState(() {
      _results = results;
      _profiles = profiles;
      _loading = false;
    });
  }

  void _toggleOption(String code) {
    if (_closed || _voting) return;
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile to vote.');
      return;
    }

    setState(() {
      if (poll.multipleChoice) {
        _selected.contains(code) ? _selected.remove(code) : _selected.add(code);
      } else {
        _selected
          ..clear()
          ..add(code);
      }
    });
  }

  Future<void> _submitVote() async {
    final interactions = InteractionsScope.of(context);
    if (interactions == null || !interactions.canSign) {
      _message('Connect a key in Profile to vote.');
      return;
    }
    if (_selected.isEmpty) {
      _message('Tap an option first.');
      return;
    }

    setState(() => _voting = true);
    try {
      final accepted = await interactions.votePoll(
        poll.event,
        _selected.toList(),
      );
      if (!mounted) return;
      if (accepted > 0) {
        _locallyPublishedVote = Set.of(_selected);
        _selected.clear();
        _changingVote = false;
        _message(
          'Vote published to at least $accepted relay${accepted == 1 ? '' : 's'}.',
        );
        await _loadResults();
      } else {
        _message('No relay accepted your vote.');
      }
    } on PublishOutcomeUnknown {
      _message('Could not confirm the vote. Check the poll before retrying.');
    } catch (_) {
      _message('Could not sign or publish the vote.');
    } finally {
      if (mounted) setState(() => _voting = false);
    }
  }

  String _endsAt(int unix) {
    final remaining = DateTime.fromMillisecondsSinceEpoch(unix * 1000)
        .difference(DateTime.now());
    if (remaining.isNegative) return 'Closed';
    if (remaining.inHours < 1) return 'Ends in ${remaining.inMinutes}m';
    if (remaining.inDays < 1) return 'Ends in ${remaining.inHours}h';
    return 'Ends in ${remaining.inDays}d';
  }

  bool _shownSelected(String code) {
    if (_changingVote || _selected.isNotEmpty) return _selected.contains(code);
    return _previousVote.contains(code);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final event = poll.event;
    final npub = event.authorNpub;
    final name = widget.profile?.bestName ?? shortNpub(npub);
    final voters = _results?.voters ?? const <PollVoter>[];
    final showResults = _voted || _closed;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                MolStrAvatar(
                  name: name,
                  picture: widget.profile?.picture,
                  loadImages: widget.loadImages,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (name != shortNpub(npub))
                        Text(
                          shortNpub(npub),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.mono.copyWith(
                            fontSize: 11.5,
                            color: tokens.textMuted,
                          ),
                        ),
                      if (widget.profile?.nip05 != null)
                        Nip05Badge(
                          identifier: widget.profile!.nip05!,
                          pubkey: event.pubkey,
                        ),
                    ],
                  ),
                ),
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
            const SizedBox(height: 12),
            NoteText(
                content: event.content,
                style: theme.textTheme.titleMedium,
                loadImages: widget.loadImages),
            const SizedBox(height: 10),
            for (final option in poll.options) ...[
              _OptionTile(
                label: option.label,
                selected: _shownSelected('${option.index}'),
                votes: showResults && _results?.available == true
                    ? (_results?.optionCounts['${option.index}'] ?? 0)
                    : null,
                totalVoters: showResults ? _results?.voterCount : null,
                enabled: !_closed && !_voting && (!_voted || _changingVote),
                multiple: poll.multipleChoice,
                onTap: () => _toggleOption('${option.index}'),
              ),
              const SizedBox(height: 6),
            ],
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Chip(
                  label: Text(
                    poll.multipleChoice ? 'Multiple choice' : 'Single choice',
                  ),
                ),
                if (poll.endsAt != null)
                  Chip(
                    label: Text(
                      _endsAt(poll.endsAt!),
                      style: tabularStyle(theme.textTheme.labelMedium),
                    ),
                  ),
                if (showResults && _results?.available == true)
                  Chip(
                    label: Text(
                      'Voters observed: ${voters.length}',
                      style: tabularStyle(theme.textTheme.labelMedium),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _loading
                  ? 'Loading votes…'
                  : _results?.available == false
                      ? 'Votes unavailable. Refresh and check your relays.'
                      : showResults
                          ? 'Counts observed on your relays.'
                          : 'Results appear after you vote or the poll closes.',
              style: theme.textTheme.bodySmall,
            ),
            if (showResults && voters.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Voters', style: theme.textTheme.titleSmall),
              for (final voter in voters.take(12))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: MolStrAvatar(
                    name: _profiles[voter.pubkey]?.bestName ?? voter.pubkey,
                    picture: _profiles[voter.pubkey]?.picture,
                    loadImages: widget.loadImages,
                    radius: 16,
                  ),
                  title: Text(
                    _profiles[voter.pubkey]?.bestName ??
                        shortNpub(voter.pubkey),
                  ),
                  subtitle: Text(_describeResponse(voter.responses)),
                  onTap: () {
                    final interactions = InteractionsScope.of(context);
                    if (interactions == null) return;
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => UserProfilePage(
                          pubkey: voter.pubkey,
                          interactions: interactions,
                          loadImages: widget.loadImages,
                        ),
                      ),
                    );
                  },
                ),
            ],
            const SizedBox(height: 8),
            if (_closed)
              const Text('Voting closed.')
            else if (_voted && !_changingVote)
              TextButton(
                onPressed: () => setState(() {
                  _selected
                    ..clear()
                    ..addAll(_previousVote);
                  _changingVote = true;
                }),
                child: const Text('Change vote'),
              )
            else
              FilledButton.icon(
                onPressed: _voting ? null : _submitVote,
                icon: const Icon(Icons.how_to_vote),
                label: Text(_voting
                    ? 'Publishing…'
                    : (_changingVote ? 'Update vote' : 'Vote')),
              ),
            if (widget.provenance.isNotEmpty)
              Text(widget.provenance, style: theme.textTheme.bodySmall),
            const Divider(height: 20),
            NoteActionBar(
              event: event,
              profile: widget.profile,
              loadImages: widget.loadImages,
              engagement: widget.engagement,
              inThread: widget.inThread,
              onInteractionPublished: widget.onInteractionPublished,
            ),
          ],
        ),
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.label,
    required this.selected,
    required this.votes,
    required this.totalVoters,
    required this.enabled,
    required this.multiple,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final int? votes;
  final int? totalVoters;
  final bool enabled;
  final bool multiple;
  final VoidCallback onTap;

  static String _voteShare(int votes, int? totalVoters) {
    final total = totalVoters;
    if (total == null || total <= 0) return '$votes';
    return '${((votes / total) * 100).round()}%';
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final fraction = totalVoters == null || totalVoters == 0 || votes == null
        ? 0.0
        : votes! / totalVoters!;

    return Material(
      color: Theme.of(context)
          .colorScheme
          .surfaceContainerHighest
          .withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Stack(
          children: [
            Positioned.fill(
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: fraction,
                child: ColoredBox(color: color.withValues(alpha: 0.18)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(
                    multiple
                        ? selected
                            ? Icons.check_box
                            : Icons.check_box_outline_blank
                        : selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                    color: selected ? color : null,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(label)),
                  if (votes != null)
                    Text(
                      _voteShare(votes!, totalVoters),
                      style: tabularStyle(
                        Theme.of(context).textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
