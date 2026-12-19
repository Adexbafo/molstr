import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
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
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _load() async {
    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    if (me == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    final query = await widget.relayService.queryEvents(
      {
        'kinds': [0],
        'authors': [me.pubkey],
        'limit': 1
      },
      widget.relays,
    );

    String? address;
    if (query.reachedRelay && query.events.isNotEmpty) {
      final profile = ProfileMetadata.fromKind0(query.events.first);
      address = profile?.moneroAddress;
    }

    if (mounted) {
      setState(() {
        _address = address;
        _loading = false;
      });
    }
  }

  /// Beta day-2 #2: republishes the kind-0 profile without the Monero
  /// address so other profile fields survive.
  Future<void> _remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove Monero address?'),
        content: const Text(
          'Your profile will be republished without the Monero address. '
          'Relays that cached the old profile may keep showing it for a '
          'while.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    if (me == null) {
      _message('Connect a key in Profile first.');
      return;
    }

    try {
      // Merge with existing kind 0 so other profile fields survive.
      String content = jsonEncode(<String, dynamic>{});
      final query = await widget.relayService.queryEvents(
        {
          'kinds': [0],
          'authors': [me.pubkey],
          'limit': 1
        },
        widget.relays,
      );
      if (query.reachedRelay && query.events.isNotEmpty) {
        try {
          final decoded = safeJsonDecode(query.events.first.content);
          if (decoded is Map<String, dynamic>) {
            decoded.remove('monero_address');
            content = jsonEncode(decoded);
          }
        } catch (_) {
          // A corrupt kind-0 is replaced by an empty profile map.
        }
      }

      final event = await widget.identityService.signEvent(
        kind: 0,
        content: content,
      );
      final results = await widget.relayService.publishEvent(
        event,
        widget.relays,
      );
      final ok = results.values.where((v) => v == 'ok').length;
      if (!mounted) return;
      setState(() => _address = null);
      _message(
        ok > 0
            ? 'Monero address removed from $ok relay(s).'
            : 'No relay accepted the update.',
      );
    } catch (_) {
      _message('Could not publish. Is a key connected?');
    }
  }

  Future<void> _edit() async {
    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    if (me == null) {
      _message('Connect a key in Profile to save a Monero address.');
      return;
    }

    final controller = TextEditingController(text: _address ?? '');
    final newAddress = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Monero receiving address'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Monero address',
                hintText: '4... or 8...',
                helperText:
                    'Mainnet only. Address type, encoding and checksum are checked.',
                helperMaxLines: 2,
              ),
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
            child: const Text('Save'),
          ),
        ],
      ),
    );
    // Deliberately not disposing here (see note_actions.dart): the dialog
    // exit animation still holds the TextField — same red-screen crash as
    // the quote dialog (beta finding: Monero add red screen).
    if (newAddress == null || newAddress.isEmpty) return;

    if (!isValidMoneroAddress(newAddress)) {
      _message(
        'Invalid Monero mainnet address: check the full address and checksum. '
        'Testnet and stagenet are not supported.',
      );
      return;
    }

    // Merge with existing kind 0 so other profile fields survive.
    String content = jsonEncode({'monero_address': newAddress});
    final query = await widget.relayService.queryEvents(
      {
        'kinds': [0],
        'authors': [me.pubkey],
        'limit': 1
      },
      widget.relays,
    );
    if (query.reachedRelay && query.events.isNotEmpty) {
      try {
        final decoded = safeJsonDecode(query.events.first.content);
        if (decoded is Map<String, dynamic>) {
          decoded['monero_address'] = newAddress;
          content = jsonEncode(decoded);
        }
      } catch (_) {
        // A corrupt kind-0 is replaced by the new content.
      }
    }

    try {
      final event = await widget.identityService.signEvent(
        kind: 0,
        content: content,
      );
      final results = await widget.relayService.publishEvent(
        event,
        widget.relays,
      );
      final ok = results.values.where((v) => v == 'ok').length;
      if (!mounted) return;
      setState(() => _address = newAddress);
      _message(
        ok > 0
            ? 'Monero address saved to $ok relay(s).'
            : 'No relay accepted the update.',
      );
    } catch (_) {
      _message('Could not publish. Is a key connected?');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final receivingAddress = _address?.trim();
    final addressValid =
        receivingAddress != null && isValidMoneroAddress(receivingAddress);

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
                        if (addressValid)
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
                              onPressed: addressValid
                                  ? () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: receivingAddress),
                                      );
                                      _message('Address copied.');
                                    }
                                  : null,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Copy'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _edit,
                              icon: const Icon(Icons.edit, size: 18),
                              label: const Text('Edit'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _address == null ? null : _remove,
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
                          onPressed: _edit,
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
