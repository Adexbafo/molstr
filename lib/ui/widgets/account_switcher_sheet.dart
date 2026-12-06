import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../features/onboarding/onboarding_page.dart';
import '../theme/app_design_tokens.dart';
import 'molstr_avatar.dart';

Future<bool?> showAccountSwitcherSheet({
  required BuildContext context,
  required IdentityService identityService,
  required Identity? activeIdentity,
  required VoidCallback onRefresh,
  RelayService? relayService,
  bool loadImages = false,
  List<String> relays = const [],
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => AccountSwitcherSheet(
      identityService: identityService,
      activeIdentity: activeIdentity,
      onRefresh: onRefresh,
      relayService: relayService,
      loadImages: loadImages,
      relays: relays,
    ),
  );
}

class AccountSwitcherSheet extends StatefulWidget {
  const AccountSwitcherSheet({
    super.key,
    required this.identityService,
    required this.activeIdentity,
    required this.onRefresh,
    this.relayService,
    this.loadImages = false,
    this.relays = const [],
  });

  final IdentityService identityService;
  final Identity? activeIdentity;
  final VoidCallback onRefresh;
  final RelayService? relayService;
  final bool loadImages;
  final List<String> relays;

  @override
  State<AccountSwitcherSheet> createState() => _AccountSwitcherSheetState();
}

class _AccountSwitcherSheetState extends State<AccountSwitcherSheet> {
  List<Identity> _accounts = [];
  Map<String, ProfileMetadata> _profiles = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final accounts = await widget.identityService.listIdentities();
    if (mounted) {
      setState(() {
        _accounts = accounts;
        _loading = false;
      });
    }
    unawaited(_loadProfiles(accounts));
  }

  // Opening the switcher is a manual user action, so resolving display
  // names here is allowed under MolStr's privacy stance. Best-effort: the
  // sheet works fine without them.
  Future<void> _loadProfiles(List<Identity> accounts) async {
    final relayService = widget.relayService;
    if (relayService == null || widget.relays.isEmpty || accounts.isEmpty) {
      return;
    }
    try {
      final query = await relayService.queryEvents(
        {
          'kinds': [0],
          'authors': [for (final account in accounts) account.pubkey],
        },
        widget.relays,
      );
      final profiles = <String, ProfileMetadata>{};
      final latestEvents = <String, NostrEvent>{};
      for (final event in query.events) {
        final parsed = ProfileMetadata.fromKind0(event);
        if (parsed == null) continue;
        final current = latestEvents[event.pubkey];
        if (current == null ||
            event.createdAt > current.createdAt ||
            (event.createdAt == current.createdAt &&
                event.id.compareTo(current.id) < 0)) {
          latestEvents[event.pubkey] = event;
          profiles[event.pubkey] = parsed;
        }
      }
      if (mounted && profiles.isNotEmpty) {
        setState(() => _profiles = profiles);
      }
    } catch (_) {
      // Names are best-effort only.
    }
  }

  String _shortNpub(String npub) {
    if (npub.length <= 16) return npub;
    return '${npub.substring(0, 10)}…${npub.substring(npub.length - 6)}';
  }

  Future<void> _switch(String pubkey) async {
    await widget.identityService.switchAccount(pubkey);
    widget.onRefresh();
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _signOut() async {
    final active = widget.activeIdentity;
    if (active?.type == IdentityType.bunker) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Disconnect remote signer?'),
          content: const Text(
            'MolStr will remove this bunker connection from this device. '
            'You may also need to revoke MolStr in your signer app.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Disconnect'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    await widget.identityService.signOut();
    widget.onRefresh();
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _removeAccount(String pubkey) async {
    final account = _accounts.firstWhere((item) => item.pubkey == pubkey);
    final title = account.type == IdentityType.bunker
        ? 'Disconnect remote signer?'
        : 'Remove account?';
    final message = switch (account.type) {
      IdentityType.localKey =>
        'This removes the private key for this account from this device. '
            'Ensure you have your nsec backed up.',
      IdentityType.amber =>
        'This removes the Amber account reference from this device. '
            'Your key remains in Amber.',
      IdentityType.bunker =>
        'This removes the bunker connection from this device. '
            'You may also need to revoke MolStr in your signer app.',
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.identityService.removeAccount(pubkey);
      widget.onRefresh();
      await _load();
    }
  }

  Future<void> _addAccount() async {
    final added = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const OnboardingPage()),
    );
    if (added == true) {
      widget.onRefresh();
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: ResponsiveCenter(
          maxWidth: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Accounts', style: theme.textTheme.titleLarge),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _addAccount,
                    icon: const Icon(Icons.person_add, size: 18),
                    label: const Text('Add Account'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Center(child: CircularProgressIndicator())
              else if (_accounts.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child:
                      Center(child: Text('No accounts stored on this device.')),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _accounts.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final account = _accounts[index];
                      final isActive =
                          account.pubkey == widget.activeIdentity?.pubkey;

                      return Card(
                        color: isActive
                            ? theme.colorScheme.primary.withValues(alpha: 0.12)
                            : null,
                        child: ListTile(
                          leading: MolStrAvatar(
                            name: _profiles[account.pubkey]?.bestName ??
                                account.npub,
                            picture: _profiles[account.pubkey]?.picture,
                            loadImages: widget.loadImages,
                            radius: 18,
                          ),
                          title: Text(
                            _profiles[account.pubkey]?.bestName ??
                                _shortNpub(account.npub),
                            style: TextStyle(
                              fontWeight: isActive
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            _profiles[account.pubkey]?.bestName == null
                                ? '${isActive ? 'Active · ' : ''}${account.type.label}'
                                : '${_shortNpub(account.npub)} · '
                                    '${isActive ? 'Active · ' : ''}${account.type.label}',
                            style: TextStyle(
                              color:
                                  isActive ? theme.colorScheme.primary : null,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!isActive)
                                OutlinedButton(
                                  onPressed: () => _switch(account.pubkey),
                                  child: const Text('Switch'),
                                ),
                              IconButton(
                                tooltip: 'Remove from device',
                                icon:
                                    const Icon(Icons.delete_outline, size: 20),
                                onPressed: () => _removeAccount(account.pubkey),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 16),
              if (widget.activeIdentity != null)
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _signOut,
                    icon: const Icon(Icons.logout),
                    label: Text(
                      widget.activeIdentity?.type == IdentityType.bunker
                          ? 'Disconnect remote signer'
                          : 'Sign Out (Disconnect active session)',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
