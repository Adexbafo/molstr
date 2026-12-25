import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/monero.dart';
import '../../core/nostr/safe_json.dart';
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/molstr_qr_box.dart';

class MoneroWalletSection extends StatefulWidget {
  const MoneroWalletSection({
    super.key,
    required this.identityService,
    required this.relayService,
    required this.relays,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;

  @override
  State<MoneroWalletSection> createState() => _MoneroWalletSectionState();
}

class _MoneroWalletSectionState extends State<MoneroWalletSection> {
  String? _address;
  String? _owner;
  String? _loadError;
  bool _loading = true;
  bool _busy = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant MoneroWalletSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identityService != widget.identityService ||
        oldWidget.relayService != widget.relayService ||
        !listEquals(oldWidget.relays, widget.relays)) {
      _load();
    }
  }

  @override
  void dispose() {
    ++_revision;
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _load() async {
    final revision = ++_revision;
    final identity = widget.identityService;
    final relay = widget.relayService;
    final relays = List<String>.unmodifiable(widget.relays);
    var mutation = identity.mutationGeneration;
    bool sameLoad() =>
        mounted &&
        revision == _revision &&
        identity == widget.identityService &&
        relay == widget.relayService &&
        listEquals(relays, widget.relays);
    bool current() =>
        sameLoad() &&
        !identity.isMutatingCredentials &&
        identity.mutationGeneration == mutation;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      // Fresh display initialization only. Copy/edit/remove keep their strict
      // pre-read generation fences and cannot rebase an existing approval.
      final loaded =
          await identity.readLocalIdentityForLoad(isContextCurrent: sameLoad);
      mutation = loaded.generation;
      if (!current()) throw StateError('Context changed');
      final me = loaded.identity;
      if (me == null) {
        setState(() {
          _address = null;
          _owner = null;
          _loading = false;
        });
        return;
      }
      final query = await relay.queryEvents({
        'kinds': [0],
        'authors': [me.pubkey],
        'limit': 1,
      }, relays);
      if (!current()) throw StateError('Context changed');
      final active = await identity.currentIdentity();
      if (!current() ||
          active?.pubkey != me.pubkey ||
          active?.type != me.type) {
        throw StateError('Account changed');
      }
      final profile = _readProfile(query, me.pubkey);
      final address = ProfileMetadata.fromKind0(profile.event)?.moneroAddress;
      setState(() {
        _address = address;
        _owner = me.pubkey;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not safely load the current account profile. '
            'Reload to check it. If no profile exists, create one in Profile first; '
            'the receiving-address editor will not replace an unknown profile.';
      });
    }
  }

  Future<void> _copyReceivingAddress(String address, int revision) async {
    final identity = widget.identityService;
    final mutation = identity.mutationGeneration;
    final owner = _owner;
    bool current() =>
        mounted &&
        revision == _revision &&
        !_busy &&
        !_loading &&
        _loadError == null &&
        identity == widget.identityService &&
        !identity.isMutatingCredentials &&
        identity.mutationGeneration == mutation &&
        _address?.trim() == address &&
        owner != null &&
        _owner == owner;
    if (!current()) return;
    try {
      final active = await identity.currentIdentity();
      if (!current() || active?.pubkey != owner) {
        if (mounted && revision == _revision && !_busy) {
          setState(() => _loadError =
              'Account context changed. Reload before using this receiving address.');
        }
        return;
      }
      await Clipboard.setData(ClipboardData(text: address));
      if (current()) _message('Address copied.');
    } catch (_) {
      if (current()) {
        _message(
            'Could not safely copy the address. Reload the profile and check the account.');
      }
    }
  }

  Future<void> _edit() => _changeAddress(remove: false);
  Future<void> _remove() => _changeAddress(remove: true);

  Future<void> _changeAddress({required bool remove}) async {
    // Acquire synchronously, before account reads or opening a dialog.
    if (_busy || _loading || _loadError != null) return;
    setState(() => _busy = true);
    final revision = _revision;
    final identity = widget.identityService;
    final relay = widget.relayService;
    final relays = List<String>.unmodifiable(widget.relays);
    final mutation = identity.mutationGeneration;
    var publicationAttempted = false;
    var accountChanged = false;
    bool current() =>
        mounted &&
        revision == _revision &&
        identity == widget.identityService &&
        relay == widget.relayService &&
        listEquals(relays, widget.relays) &&
        !identity.isMutatingCredentials &&
        identity.mutationGeneration == mutation;
    Future<Identity> readAccount() async {
      if (!current()) throw StateError('Context changed');
      final active = await identity.currentIdentity();
      if (!current() || active == null) throw StateError('Account unavailable');
      return active;
    }

    try {
      // Bind consent to the account displayed before opening either dialog.
      final me = await readAccount();
      if (!mounted) return;
      if (_owner != me.pubkey) {
        accountChanged = true;
        throw StateError('Displayed account changed');
      }
      Future<void> guard() async {
        final active = await readAccount();
        if (active.pubkey != me.pubkey || active.type != me.type) {
          accountChanged = true;
          throw StateError('Account changed');
        }
      }

      String? address;
      if (remove) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove Monero address?'),
            content: const Text(
                'Your current profile will be republished without '
                'the Monero address. Relays may keep showing an older version for a while.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Remove')),
            ],
          ),
        );
        if (confirmed != true) return;
      } else {
        address = await showDialog<String>(
            context: context,
            builder: (_) =>
                _MoneroAddressDialog(initialAddress: _address ?? ''));
        if (address == null || address.isEmpty) return;
        if (!isValidMoneroAddress(address)) {
          _message(
              'Invalid Monero mainnet address: check the full address and checksum. '
              'Testnet and stagenet are not supported.');
          return;
        }
      }
      await guard();
      final query = await relay.queryEvents({
        'kinds': [0],
        'authors': [me.pubkey],
        'limit': 1,
      }, relays);
      await guard();
      // Never synthesize an empty fallback: kind 0 replaces the whole profile.
      final profile = _readProfile(query, me.pubkey);
      final metadata = Map<String, dynamic>.of(profile.metadata);
      if (remove) {
        metadata.remove('monero_address');
      } else {
        metadata['monero_address'] = address;
      }
      final content = jsonEncode(metadata);
      final tags = List<List<String>>.unmodifiable(
          profile.event.tags.map((tag) => List<String>.unmodifiable(tag)));
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (profile.event.createdAt > now) {
        throw StateError('Profile clock is ahead');
      }
      final timestamp = profile.event.createdAt == now ? now + 1 : now;
      final event = await identity.signEvent(
          kind: 0, content: content, tags: tags, createdAt: timestamp);
      await guard();
      // External signers must return exactly the intended account and payload.
      if (event.pubkey != me.pubkey ||
          event.kind != 0 ||
          event.content != content ||
          event.createdAt != timestamp ||
          jsonEncode(event.tags) != jsonEncode(tags) ||
          !event.verify()) {
        throw StateError('Unexpected signer result');
      }
      publicationAttempted = true;
      final results = await relay.publishEvent(event, relays);
      await guard();
      final ok = results.entries
          .where((entry) => relays.contains(entry.key) && entry.value == 'ok')
          .length;
      if (ok == 0) {
        setState(() => _loadError = 'Profile update outcome is unconfirmed. '
            'Reload and check your profile before another change.');
        _message(
            'No relay confirmed the update. It may still have been received. '
            'The displayed address was not changed. Reload and check your profile '
            'before trying again. No new update is started automatically.');
        return;
      }
      setState(() {
        _address = remove ? null : address;
        ++_revision;
      });
      _message(
          'Profile update accepted by $ok relay(s). Other relays may still show an older version.');
    } catch (_) {
      if (!mounted || revision != _revision) return;
      if (publicationAttempted) {
        setState(() => _loadError = 'Profile update outcome is unconfirmed. '
            'Reload and check your profile before another change.');
      } else if (accountChanged || !current()) {
        setState(() => _loadError = 'Account or wallet-view context changed. '
            'Reload before using this receiving address.');
      }
      _message(publicationAttempted
          ? 'Profile update outcome is unconfirmed. Relays may have received it. '
              'Reload and check your profile before trying again. No new update is started automatically.'
          : 'Profile update stopped: the account or existing profile could not be safely verified. '
              'MolStr did not publish a replacement. Reload, or create/repair your profile in Profile first.');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (revision == _revision && !current()) {
            _loadError ??= 'Account or wallet-view context changed. '
                'Reload before using this receiving address.';
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final receivingAddress = _address?.trim();
    final addressValid =
        receivingAddress != null && isValidMoneroAddress(receivingAddress);
    final canReceive = addressValid && !_busy && _loadError == null;
    final revision = _revision;

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      children: [
        ResponsiveCenter(
          maxWidth: MolStrWidths.formMax,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_loadError != null) ...[
                Text(_loadError!),
              ],
              if (_busy) const Text('Profile update in progress…'),
              Icon(
                Icons.lock_outline,
                size: 52,
                color: tokens.accentPrimary,
              ),
              const SizedBox(height: 16),
              Text(
                'Monero',
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Show a Monero address so others can tip you privately. '
                'MolStr does not hold a seed, run a node, or track payments.',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: tokens.textMuted),
                textAlign: TextAlign.center,
              ),
              TextButton.icon(
                onPressed: _busy ? null : _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Reload profile'),
              ),
              const SizedBox(height: 24),
              if (_address != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Text(
                          'Receiving address',
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 16),
                        if (canReceive)
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final qrSize = math.min(
                                180.0,
                                math.max(120.0, constraints.maxWidth - 24),
                              );
                              return MolStrQrBox(
                                  data: receivingAddress, size: qrSize);
                            },
                          ),
                        const SizedBox(height: 16),
                        if (!addressValid)
                          const Text(
                              'Saved address failed mainnet encoding/checksum validation. '
                              'No receiving QR is offered. Edit or remove the address; saved data was not changed.'),
                        SelectableText(
                          _address!,
                          textAlign: TextAlign.center,
                          style: tokens.mono.copyWith(
                            fontSize: 12,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: canReceive
                                  ? () => _copyReceivingAddress(
                                      receivingAddress, revision)
                                  : null,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Copy'),
                            ),
                            OutlinedButton.icon(
                              onPressed:
                                  _busy || _loadError != null ? null : _edit,
                              icon: const Icon(Icons.edit, size: 18),
                              label: const Text('Edit'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _busy ||
                                      _loadError != null ||
                                      _address == null
                                  ? null
                                  : _remove,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Remove'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        const Text('No Monero address set.'),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _busy || _loadError != null ? null : _edit,
                          icon: const Icon(Icons.add),
                          label: const Text('Add Monero address'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Monero payments are private. When someone tips you, '
                    'MolStr opens their external Monero wallet with a payment '
                    'request. MolStr never confirms the payment — only the '
                    'sender\'s wallet and the Monero blockchain know that.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Read-only selection: malformed or missing current metadata is never replaced
/// by an empty profile. Relay visibility does not prove global freshness.
({NostrEvent event, Map<String, dynamic> metadata}) _readProfile(
    RelayQueryResult query, String pubkey) {
  if (!query.reachedRelay || query.events.isEmpty) {
    throw const FormatException('Current profile unavailable');
  }
  final events = List<NostrEvent>.of(query.events);
  for (final event in events) {
    if (event.kind != 0 || event.pubkey != pubkey || !event.verify()) {
      throw const FormatException('Unverified profile');
    }
  }
  events.sort((a, b) {
    final time = b.createdAt.compareTo(a.createdAt);
    return time != 0 ? time : a.id.compareTo(b.id);
  });
  final latest = events.first;
  final metadata = safeJsonDecode(latest.content);
  if (metadata is! Map<String, dynamic>) {
    throw const FormatException('Invalid profile metadata');
  }
  return (event: latest, metadata: metadata);
}

// Own the controller for the full route lifetime, including exit animation.
class _MoneroAddressDialog extends StatefulWidget {
  const _MoneroAddressDialog({required this.initialAddress});
  final String initialAddress;
  @override
  State<_MoneroAddressDialog> createState() => _MoneroAddressDialogState();
}

class _MoneroAddressDialogState extends State<_MoneroAddressDialog> {
  late final _controller = TextEditingController(text: widget.initialAddress);
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Monero receiving address'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
              child: TextField(
            controller: _controller,
            minLines: 1,
            maxLines: 3,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
                labelText: 'Monero address',
                hintText: '4... or 8...',
                helperText:
                    'Mainnet only. Address type, encoding and checksum are checked.',
                helperMaxLines: 2),
          )),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, _controller.text.trim()),
              child: const Text('Save')),
        ],
      );
}
