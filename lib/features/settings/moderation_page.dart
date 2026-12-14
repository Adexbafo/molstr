import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_lists.dart';

/// Blocks are deliberately local-only. NIP-51 mutes may be public or private;
/// never misrepresent either feature as preventing remote access to public posts.
class ModerationPage extends StatefulWidget {
  const ModerationPage({super.key, required this.interactions});
  final Interactions interactions;

  @override
  State<ModerationPage> createState() => _ModerationPageState();
}

class _ModerationPageState extends State<ModerationPage> {
  String? _me;
  bool _busy = true;
  String? _status;
  Set<String> _people = {}, _notes = {}, _blocks = {};

  NostrListService get _lists => NostrListService(
        identityService: widget.interactions.identityService,
        relayService: widget.interactions.relayService,
        preferences: widget.interactions.preferences,
      );
  String get _blockKey => 'molstr.blocks.v1.$_me';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _busy = true);
    try {
      final me = await widget.interactions.identityService.currentIdentity();
      if (!mounted) return;
      _me = me?.pubkey;
      if (me == null) {
        setState(() => _status = 'Connect an account in Profile first.');
        return;
      }
      setState(() {
        _people = _lists.cachedIds(me.pubkey, kMuteListKind, tagName: 'p');
        _notes = _lists.cachedIds(me.pubkey, kMuteListKind);
        _blocks =
            (widget.interactions.preferences.getStringList(_blockKey) ?? [])
                .toSet();
      });
      final people = await _lists.sync(
        kind: kMuteListKind,
        relays: widget.interactions.relays,
        tagName: 'p',
      );
      final notes = await _lists.sync(
        kind: kMuteListKind,
        relays: widget.interactions.relays,
      );
      if (!mounted) return;
      setState(() {
        _people = people ?? _people;
        _notes = notes ?? _notes;
        _status = people == null || notes == null
            ? 'Showing cached mutes. Relay access or private-list permission may be unavailable. No list was overwritten.'
            : null;
      });
    } catch (_) {
      if (mounted) {
        setState(() =>
            _status = 'Could not refresh lists. Cached entries are retained.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(String type, String value, bool add) async {
    if (_busy || _me == null) return;
    setState(() => _busy = true);
    try {
      if ((await widget.interactions.identityService.currentIdentity())
              ?.pubkey !=
          _me) {
        throw StateError('Account changed');
      }
      if (type == 'block') {
        final next = {..._blocks};
        if (add) {
          next.add(value);
        } else {
          next.remove(value);
        }
        if (!await widget.interactions.preferences
            .setStringList(_blockKey, next.toList()..sort())) {
          throw StateError('Storage unavailable');
        }
        if (mounted) setState(() => _blocks = next);
      } else {
        final result = await _lists.toggle(
          kind: kMuteListKind,
          eventId: value,
          add: add,
          tagName: type == 'person' ? 'p' : 'e',
          relays: widget.interactions.relays,
        );
        if (result != ListUpdateResult.published) {
          throw StateError('List update not confirmed');
        }
        if (mounted) {
          setState(() {
            final values = type == 'person' ? _people : _notes;
            if (add) {
              values.add(value);
            } else {
              values.remove(value);
            }
          });
        }
      }
      if (mounted) {
        setState(() =>
            _status = 'List updated. Return to the feed to apply the change.');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status =
            'Change not confirmed. Account, private-list permission, or relay access may have changed. Refresh before retrying.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add(String type) async {
    var entered = '';
    final input = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(type == 'note'
            ? 'Mute a note'
            : type == 'block'
                ? 'Block a user locally'
                : 'Mute a user'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(type == 'block'
              ? 'Local to this installation and account. Does not stop anyone reading your public posts.'
              : 'New entries are public NIP-51 mute tags. Removing an entry also removes its private copy, if readable.'),
          TextField(
              onChanged: (value) => entered = value,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                  labelText: type == 'note'
                      ? 'note ID (64 hex)'
                      : 'npub or 64-character hex public key')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, entered.trim()),
              child: const Text('Add')),
        ],
      ),
    );
    if (input == null || !mounted) return;
    String value;
    try {
      value = input.startsWith('npub') && type != 'note'
          ? Nip19.hexFromNpub(input)
          : input.toLowerCase();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
        throw const FormatException();
      }
    } catch (_) {
      setState(() => _status = 'Enter a valid public key or note ID.');
      return;
    }
    await _change(type, value, true);
  }

  Widget _section(String title, String type, Set<String> values) => Card(
        child: Column(children: [
          ListTile(
              title: Text('$title (${values.length})'),
              trailing: IconButton(
                  tooltip: 'Add',
                  onPressed: _busy || _me == null ? null : () => _add(type),
                  icon: const Icon(Icons.add))),
          if (values.isEmpty) const ListTile(title: Text('No cached entries')),
          for (final value in values.toList()..sort())
            ListTile(
              title: SelectableText(value,
                  style: Theme.of(context).textTheme.bodySmall),
              trailing: TextButton(
                  onPressed: _busy ? null : () => _change(type, value, false),
                  child: Text(type == 'block' ? 'Unblock' : 'Unmute')),
            ),
        ]),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Muted & blocked'), actions: [
          IconButton(
              onPressed: _busy ? null : _load,
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh)),
        ]),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Text(
              'Mutes sync with NIP-51. Blocks stay on this device. These controls hide note cards, not public network access or all notification types.'),
          if (_busy) const LinearProgressIndicator(),
          if (_status != null)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(_status!)),
          _section('Muted users', 'person', _people),
          _section('Muted notes', 'note', _notes),
          _section('Locally blocked users', 'block', _blocks),
        ]),
      );
}
