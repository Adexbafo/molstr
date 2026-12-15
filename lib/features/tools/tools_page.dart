import 'dart:async';
import 'package:flutter/material.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/relay_health.dart';
import '../../core/payments/nwc.dart';
import '../../core/payments/nwc_cipher.dart';
import '../../core/payments/nwc_store.dart';
import '../../core/payments/zap_sqlite_library.dart';
import '../../ui/theme/app_design_tokens.dart';

class ToolsPage extends StatefulWidget {
  const ToolsPage({
    super.key,
    required this.identityService,
    required this.relayService,
    required this.relays,
    required this.preferences,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final SharedPreferences preferences;

  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  Identity? _identity;
  bool _testingRelays = false;
  bool _testingNwc = false;
  bool _probingSecurityRuntime = false;
  Bolt11NativeRuntimeStatus? _bolt11RuntimeStatus;
  ZapSqliteRuntimeStatus? _sqliteRuntimeStatus;
  bool? _hybridRuntimeReady;
  final Map<String, String> _relayLatency = {};

  @override
  void initState() {
    super.initState();
    _loadIdentity();
  }

  Future<void> _testNwcConnection() async {
    final store = NwcStore();
    final me = _identity;
    if (me == null) {
      _message('Connect a key in Profile first.');
      return;
    }
    final connection = await store.load(me.pubkey);
    if (connection == null) {
      _message('No NWC wallet connected. Connect one in Wallet first.');
      return;
    }

    setState(() => _testingNwc = true);
    try {
      final NwcEncryption encryption = await store.loadEncryption(me.pubkey);
      final response = await walletGetInfo(
        connection: connection,
        relayService: widget.relayService,
        encryption: encryption,
      );
      if (!mounted) return;
      if (response == null) {
        _message('NWC get_info: no response within 30 seconds.');
      } else if (!response.success) {
        _message(
          'NWC refused: ${response.errorCode ?? 'unknown'}'
          '${response.errorMessage == null ? '' : ' — ${response.errorMessage}'}',
        );
      } else {
        final methods = (response.result['methods'] as List?)
                ?.whereType<String>()
                .join(', ') ??
            'none';
        _message('NWC verified. Methods: $methods');
      }
    } catch (e) {
      _message(
        'NWC test failed: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => _testingNwc = false);
    }
  }

  Future<void> _loadIdentity() async {
    final id = await widget.identityService.currentIdentity();
    if (mounted) setState(() => _identity = id);
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _clearImageCache() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    _message('Image memory cache cleared.');
  }

  Future<void> _clearNip05Cache() async {
    final keys =
        widget.preferences.getKeys().where((k) => k.startsWith('nip05'));
    var count = 0;
    for (final k in keys) {
      await widget.preferences.remove(k);
      count++;
    }
    _message('Cleared $count cached NIP-05 verification entries.');
  }

  Future<void> _clearLocalInteractions() async {
    for (final key in widget.preferences.getKeys().where(
      (key) => key == 'interactions.liked' || key.startsWith('interactions.liked.'),
    ).toList()) {
      await widget.preferences.remove(key);
    }
    await widget.preferences.remove('interactions.reposted');
    _message('Local like and repost markers cleared.');
  }

  Future<void> _testRelays() async {
    if (widget.relays.isEmpty) {
      _message('No relays configured.');
      return;
    }
    setState(() {
      _testingRelays = true;
      _relayLatency.clear();
    });

    final healthService = RelayHealthService();
    for (final relay in widget.relays) {
      final health = await healthService.measure(relay);
      if (mounted) {
        setState(() {
          _relayLatency[relay] = health.ok
              ? '${health.latencyMs ?? 0} ms'
              : (health.error ?? 'Failed / Timed out');
        });
      }
    }

    if (mounted) setState(() => _testingRelays = false);
  }

  Future<void> _probeSecurityRuntimes() async {
    setState(() => _probingSecurityRuntime = true);
    try {
      final bolt11 = probeBolt11NativeRuntime();
      final sqlite = probeZapSqliteRuntime();
      final hybrid = probeHybridBackupRuntime();
      if (!mounted) return;
      setState(() {
        _bolt11RuntimeStatus = bolt11;
        _sqliteRuntimeStatus = sqlite;
        _hybridRuntimeReady = hybrid;
      });
      if (bolt11 == Bolt11NativeRuntimeStatus.ready) {
        _message('Native BOLT11 secp256k1 verifier passed self-test.');
      } else {
        _message(
          'Native BOLT11 verifier unavailable — zap invoice verification fails closed.',
        );
      }
    } finally {
      if (mounted) setState(() => _probingSecurityRuntime = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return Scaffold(
      appBar: AppBar(title: const Text('Tools & Diagnostics')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          ResponsiveCenter(
            maxWidth: MolStrWidths.feedMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Cache Management', style: textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.image_outlined),
                        title: const Text('Clear Image Cache'),
                        subtitle: const Text(
                            'Frees memory used by avatars and note previews'),
                        trailing: OutlinedButton(
                          onPressed: _clearImageCache,
                          child: const Text('Clear'),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.verified_outlined),
                        title: const Text('Clear NIP-05 Cache'),
                        subtitle: const Text(
                            'Forces fresh domain checks for verified badges'),
                        trailing: OutlinedButton(
                          onPressed: _clearNip05Cache,
                          child: const Text('Clear'),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.history_outlined),
                        title: const Text('Reset Local Interaction History'),
                        subtitle: const Text(
                            'Clears local "Liked" and "Reposted" highlighted state'),
                        trailing: OutlinedButton(
                          onPressed: _clearLocalInteractions,
                          child: const Text('Reset'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text('Security Runtime Diagnostics',
                    style: textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'Native Cryptographic & Routing Self-Test',
                              style: textTheme.titleSmall,
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _probingSecurityRuntime
                                  ? null
                                  : _probeSecurityRuntimes,
                              icon: _probingSecurityRuntime
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.verified_user_outlined,
                                      size: 16,
                                    ),
                              label: Text(
                                _probingSecurityRuntime
                                    ? 'Checking…'
                                    : 'Run Self-Test',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Icon(
                              TorProxyService.isTorRoutingActive
                                  ? Icons.shield_outlined
                                  : Icons.public,
                              size: 16,
                              color: TorProxyService.isTorRoutingActive
                                  ? tokens.statusSecure
                                  : tokens.textMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                TorProxyService.isTorRoutingActive
                                    ? 'Routing: Tor SOCKS5 fail-closed active'
                                    : 'Routing: Direct HTTPS/WSS (clearnet .onion blocked)',
                                style: textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(
                              _bolt11RuntimeStatus ==
                                      Bolt11NativeRuntimeStatus.ready
                                  ? Icons.check_circle_outline
                                  : Icons.radio_button_unchecked,
                              size: 16,
                              color: _bolt11RuntimeStatus ==
                                      Bolt11NativeRuntimeStatus.ready
                                  ? tokens.statusSecure
                                  : (_bolt11RuntimeStatus ==
                                          Bolt11NativeRuntimeStatus.unavailable
                                      ? Theme.of(context).colorScheme.error
                                      : tokens.textMuted),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                switch (_bolt11RuntimeStatus) {
                                  Bolt11NativeRuntimeStatus.ready =>
                                    'BOLT11 FFI verifier: Ready (low-S & checksum vectors verified)',
                                  Bolt11NativeRuntimeStatus.unavailable =>
                                    'BOLT11 FFI verifier: Unavailable (zaps fail closed)',
                                  null =>
                                    'BOLT11 FFI verifier: Tap Run Self-Test to verify bundled Rust asset',
                                },
                                style: textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                            _hybridRuntimeReady == null
                                ? 'Hybrid backup: Tap Run Self-Test (experimental, not audited)'
                                : _hybridRuntimeReady!
                                    ? 'Hybrid backup FFI: Round-trip and tamper rejection passed (not an audit)'
                                    : 'Hybrid backup FFI: Unavailable — backup fails closed',
                            style: textTheme.bodySmall),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(
                              _sqliteRuntimeStatus ==
                                      ZapSqliteRuntimeStatus.ready
                                  ? Icons.check_circle_outline
                                  : Icons.info_outline,
                              size: 16,
                              color: _sqliteRuntimeStatus ==
                                      ZapSqliteRuntimeStatus.ready
                                  ? tokens.statusSecure
                                  : tokens.textMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                switch (_sqliteRuntimeStatus) {
                                  ZapSqliteRuntimeStatus.ready =>
                                    'SQLite journal runtime: Ready',
                                  ZapSqliteRuntimeStatus.unavailable =>
                                    'SQLite journal runtime: Not bundled on this target (external-wallet zaps active; auto-NWC disabled)',
                                  null =>
                                    'SQLite journal runtime: Tap Run Self-Test to inspect',
                                },
                                style: textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text('Wallet Diagnostics', style: textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.security_outlined),
                    title: const Text('Test NWC encrypted connection'),
                    subtitle: const Text(
                      'Sends a read-only get_info request to your connected '
                      'wallet. Spends nothing.',
                    ),
                    trailing: _testingNwc
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right),
                    onTap: _testingNwc ? null : _testNwcConnection,
                  ),
                ),
                const SizedBox(height: 24),
                Text('Relay Latency & Diagnostics',
                    style: textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Configured Relays (${widget.relays.length})',
                                style: tabularStyle(textTheme.titleSmall),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.icon(
                              onPressed: _testingRelays ? null : _testRelays,
                              icon: _testingRelays
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.speed, size: 16),
                              label: Text(
                                  _testingRelays ? 'Testing…' : 'Ping Relays'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (widget.relays.isEmpty)
                          const Text('No relays configured.')
                        else
                          for (final r in widget.relays)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: SelectableText(
                                      r,
                                      style: tokens.mono.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    _relayLatency[r] ?? 'Not tested',
                                    style: tabularStyle(
                                      tokens.mono.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: _relayLatency[r]
                                                    ?.contains('ms') ==
                                                true
                                            ? tokens.statusSecure
                                            : (_relayLatency[r]
                                                        ?.contains('Failed') ==
                                                    true
                                                ? Theme.of(context)
                                                    .colorScheme
                                                    .error
                                                : tokens.textMuted),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text('Identity Diagnostics', style: textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _identity == null
                        ? const Text('No local Nostr identity connected.')
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Public Key (npub)',
                                  style: textTheme.titleSmall),
                              const SizedBox(height: 4),
                              SelectableText(
                                _identity!.npub,
                                style: tokens.mono.copyWith(
                                  color:
                                      Theme.of(context).colorScheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text('Public Key (Hex)',
                                  style: textTheme.titleSmall),
                              const SizedBox(height: 4),
                              SelectableText(
                                _identity!.pubkey,
                                style: tokens.mono.copyWith(
                                  color:
                                      Theme.of(context).colorScheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Icon(Icons.lock_outline,
                                      size: 16, color: tokens.statusSecure),
                                  const SizedBox(width: 6),
                                  const Expanded(
                                    child: Text(
                                      'Private key secured in OS Keyring / '
                                      'Secure Storage',
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
