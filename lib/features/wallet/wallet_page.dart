import 'package:flutter/material.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/nwc.dart';
import '../../core/payments/nwc_cipher.dart';
import '../../core/payments/nwc_store.dart';
import '../../ui/theme/app_design_tokens.dart';
import 'monero_wallet_section.dart';
import 'zap_recovery_page.dart';

class WalletPage extends StatefulWidget {
  const WalletPage({
    super.key,
    required this.identityService,
    required this.relayService,
    required this.relays,
    this.infoProbe,
    this.getInfo,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  @visibleForTesting
  final Future<NwcInfoProbeResult> Function(NwcConnection)? infoProbe;
  @visibleForTesting
  final Future<NwcResponse?> Function(NwcConnection, NwcEncryption)? getInfo;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> {
  final _store = NwcStore();
  final _uriController = TextEditingController();

  bool _loading = true;
  bool _busy = false;
  NwcConnection? _connection;
  NwcEncryption _encryption = NwcEncryption.nip44V2;
  String? _info;
  String? _error;
  String? _balanceText;
  bool _canPay = false;
  DateTime? _statusAt;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _uriController.dispose();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _restore() async {
    final me = await widget.identityService.currentIdentity();
    if (me == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final connection = await _store.load(me.pubkey);
    final encryption = await _store.loadEncryption(me.pubkey);
    if (!mounted) return;

    if (connection == null) {
      setState(() => _loading = false);
      return;
    }

    setState(() {
      _connection = connection;
      _encryption = encryption;
      _loading = false;
    });

    await _checkStatus();
  }

  Future<void> _connect() async {
    if (_busy) return;
    final uri = _uriController.text.trim();

    if (uri.isEmpty) {
      setState(
          () => _error = 'Paste a nostr+walletconnect:// connection string.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    if (me == null) {
      setState(() {
        _busy = false;
        _error = 'Connect a key in Profile to use the wallet.';
      });
      return;
    }

    try {
      final connection = NwcConnection.parse(uri);
      final probe = await (widget.infoProbe?.call(connection) ??
          probeWalletInfo(connection: connection));
      if (!mounted) return;
      if (probe.info == null) {
        final reason = switch (probe.status) {
          NwcInfoProbeStatus.connectionFailed =>
            'Could not establish a connection to the wallet relay.',
          NwcInfoProbeStatus.subscriptionClosed =>
            'The wallet relay closed the information request.',
          NwcInfoProbeStatus.timedOut =>
            'The wallet relay did not finish the information request in time.',
          NwcInfoProbeStatus.noInfoEvent =>
            'The wallet relay responded but provided no service-information event.',
          NwcInfoProbeStatus.invalidInfoEvent =>
            'The relay returned an invalid or unexpected service-information event.',
          NwcInfoProbeStatus.found =>
            'The service information was unavailable.',
        };
        final save = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                  title: const Text('Wallet not verified'),
                  content: Text(
                      '$reason\n\nYou can save this configuration unverified and try a read-only wallet check. Saving does not confirm a working connection or send a payment.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Save unverified')),
                  ],
                ));
        if (!mounted) return;
        if (save != true) {
          setState(() {
            _busy = false;
            _error = 'Wallet configuration was not saved.';
          });
          return;
        }
      }
      final current = await widget.identityService.currentIdentity();
      if (!mounted) return;
      if (current?.pubkey != me.pubkey) {
        setState(() {
          _busy = false;
          _error = 'Account changed; wallet configuration was not saved.';
        });
        return;
      }
      await _store.save(me.pubkey, uri);
      await _store.saveEncryption(me.pubkey, NwcEncryption.nip44V2);
      if (!mounted) return;

      _uriController.clear();
      setState(() {
        _connection = connection;
        _encryption = NwcEncryption.nip44V2;
        _info = probe.info;
        _busy = false;
      });
      _message('Wallet configuration saved. Checking status…');
      await _checkStatus();
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not save or check the wallet configuration.';
      });
    }
  }

  Future<void> _checkStatus() async {
    final connection = _connection;
    if (connection == null || _busy) return;
    final me = await widget.identityService.currentIdentity();
    if (me == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final modes = <NwcEncryption>[
      _encryption,
      if (_encryption == NwcEncryption.nip44V2)
        NwcEncryption.nip04
      else
        NwcEncryption.nip44V2,
    ];

    NwcRequestUnavailable? transportProblem;
    var requestSent = false;
    for (final mode in modes) {
      NwcResponse? response;
      try {
        response = await (widget.getInfo?.call(connection, mode) ??
            walletGetInfo(
              connection: connection,
              relayService: widget.relayService,
              encryption: mode,
            ));
        requestSent = true;
      } on NwcRequestUnavailable catch (error) {
        transportProblem = error;
      } catch (_) {
        // Do not show raw exceptions: they may contain credentials.
      }
      if (!mounted) return;
      if (response == null) continue;

      _encryption = mode;
      await _store.saveEncryption(me.pubkey, mode);
      if (!mounted) return;

      if (!response.success) {
        final code = response.errorCode ?? 'unknown';
        final message = response.errorMessage;
        setState(() {
          _busy = false;
          _canPay = false;
          _statusAt = null;
          _balanceText = null;
          _error = 'Wallet refused get_info: $code'
              '${message == null ? '' : ' — $message'}';
        });
        return;
      }

      final methods =
          (response.result['methods'] as List?)?.whereType<String>().toList() ??
              const <String>[];
      final canPay = methods.contains('pay_invoice');

      String? balanceText;
      if (methods.contains('get_balance')) {
        try {
          final balanceResponse = await walletGetBalance(
            connection: connection,
            relayService: widget.relayService,
            encryption: mode,
          );
          if (!mounted) return;
          if (balanceResponse != null && balanceResponse.success) {
            final raw = balanceResponse.result['balance'];
            final msats = raw is num ? raw.toInt() : int.tryParse('$raw');
            if (msats != null) {
              balanceText = msats % 1000 == 0
                  ? '${msats ~/ 1000} sats'
                  : '${(msats / 1000).toStringAsFixed(3)} sats';
            }
          }
        } catch (_) {
          balanceText = null;
        }
      }

      setState(() {
        _canPay = canPay;
        _info = methods.isEmpty ? '—' : 'Methods: ${methods.join(', ')}';
        _balanceText = balanceText;
        _statusAt = DateTime.now();
        _busy = false;
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _busy = false;
      _canPay = false;
      _statusAt = null;
      _balanceText = null;
      _error = requestSent
          ? 'No valid wallet response was received. Wallet status is unconfirmed.'
          : transportProblem?.toString() ??
              'Could not confirm wallet status. Check the wallet relay and try again.';
    });
  }

  Future<void> _disconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect wallet?'),
        content: const Text(
          'MolStr will delete the connection secret from this device. '
          'Revoke it in your wallet too if you no longer trust this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    final me = await widget.identityService.currentIdentity();
    if (me == null || !mounted) return;
    await _store.clear(me.pubkey);
    if (!mounted) return;

    setState(() {
      _connection = null;
      _info = null;
      _error = null;
      _balanceText = null;
      _canPay = false;
      _statusAt = null;
    });
  }

  String _shortHex(String hex) {
    if (hex.length <= 20) return hex;
    return '${hex.substring(0, 10)}…${hex.substring(hex.length - 6)}';
  }

  Widget _recoveryButton(BuildContext context) => TextButton.icon(
        icon: const Icon(Icons.history),
        label: const Text('Read-only wallet-zap recovery'),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ZapRecoveryPage(
              identityService: widget.identityService,
              relayService: widget.relayService),
        )),
      );

  Widget _buildLightning(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_connection == null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          _recoveryButton(context),
          ResponsiveCenter(
            maxWidth: MolStrWidths.formMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.bolt, size: 52, color: tokens.accentPrimary),
                const SizedBox(height: 16),
                Text(
                  'Connect a Nostr Wallet Connect (NWC) wallet',
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'Paste the connection string from your Lightning wallet for '
                  'read-only connection status and balance checks. MolStr '
                  'stores the secret only in secure storage; connected-wallet '
                  'zaps require separate explicit review and payment confirmation.',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: tokens.textMuted),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                if (_error != null) ...[
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _uriController,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  maxLines: 1,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'nostr+walletconnect://…',
                    helperText: 'Spending credential — keep this private.',
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _connect,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link),
                  label: Text(_busy ? 'Connecting…' : 'Connect wallet'),
                ),
                const SizedBox(height: 12),
                Text(
                  'Prefer a read-only or budget-limited NWC credential if your '
                  'wallet supports one. Lightning zaps currently open '
                  'invoices in an external wallet.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: tokens.textMuted),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final connection = _connection!;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      children: [
        _recoveryButton(context),
        ResponsiveCenter(
          maxWidth: MolStrWidths.formMax,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _statusAt == null
                                ? Icons.info_outline
                                : Icons.check_circle,
                            color: _statusAt == null
                                ? tokens.textMuted
                                : tokens.statusSecure,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _statusAt == null
                                  ? 'Wallet configured'
                                  : 'Wallet connected',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text('Wallet service',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      SelectableText(
                        _shortHex(connection.walletPubkey),
                        style: tokens.mono.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text('Relay',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      for (final relay in connection.relays)
                        Text(
                          relay,
                          style: tokens.mono.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      const SizedBox(height: 10),
                      Text('Encryption',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      Text(_encryption.label,
                          style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 10),
                      Text('Can pay invoices',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      Text(_canPay ? 'Yes' : 'Not confirmed yet',
                          style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 10),
                      Text('Wallet info',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      SelectableText(_info ?? '—',
                          style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ),
              if (_balanceText != null) ...[
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Icon(Icons.bolt, color: tokens.accentPrimary),
                    title: Text(
                      'Balance: $_balanceText',
                      style: tabularStyle(theme.textTheme.titleMedium),
                    ),
                  ),
                ),
              ],
              if (_statusAt != null) ...[
                const SizedBox(height: 8),
                Text('Status checked just now.',
                    style: theme.textTheme.bodySmall),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : _checkStatus,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: Text(_busy ? 'Checking…' : 'Check wallet status'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _disconnect,
                icon: const Icon(Icons.link_off),
                label: const Text('Disconnect'),
              ),
              const SizedBox(height: 12),
              Text(
                'Guarded connected-wallet zaps require explicit per-payment review, '
                'confirmation and a permanent attempt journal. Wallet status uses '
                'read-only status and balance checks. For external-wallet zaps, verify the amount '
                'and recipient in your wallet and check wallet history before '
                'retrying an uncertain payment.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          ColoredBox(
            color: tokens.surfaceCard,
            child: const TabBar(
              tabs: [
                Tab(icon: Icon(Icons.bolt), text: 'Lightning'),
                Tab(icon: Icon(Icons.lock_outline), text: 'Monero'),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                _buildLightning(context),
                MoneroWalletSection(
                  identityService: widget.identityService,
                  relayService: widget.relayService,
                  relays: widget.relays,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
