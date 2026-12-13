import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/lnurl.dart';
import '../../core/payments/zap_outgoing_invoice_inspection.dart';
import '../../core/payments/zap_provider_https.dart';
import '../../core/payments/zap_provider_resolver.dart';
import '../../core/payments/zap_service.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_qr_box.dart';

final _strictMainnetBech32 = RegExp(r'^lnbc[0-9a-z]+$');

Future<void> showZapSheet({
  required BuildContext context,
  required String recipientName,
  required String recipientLud16,
  required String recipientPubkeyHex,
  required NostrEvent? noteEvent,
  required List<String> relays,
  required IdentityService identityService,
  required RelayService relayService,
  required TorProxyService? torProxyService,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ZapSheet(
      recipientName: recipientName,
      recipientLud16: recipientLud16,
      recipientPubkeyHex: recipientPubkeyHex,
      noteEvent: noteEvent,
      relays: relays,
      identityService: identityService,
      relayService: relayService,
      torProxyService: torProxyService,
    ),
  );
}

class ZapSheet extends StatefulWidget {
  const ZapSheet({
    super.key,
    required this.recipientName,
    required this.recipientLud16,
    required this.recipientPubkeyHex,
    required this.noteEvent,
    required this.relays,
    required this.identityService,
    required this.relayService,
    this.torProxyService,
    @visibleForTesting this.discoveryLookupOverride,
    @visibleForTesting this.callbackLookupOverride,
    @visibleForTesting this.routingGenerationOverride,
    @visibleForTesting this.isRouteReadyOverride,
    @visibleForTesting this.clockOverride,
  });

  final String recipientName;
  final String recipientLud16;
  final String recipientPubkeyHex;
  final NostrEvent? noteEvent;
  final List<String> relays;
  final IdentityService identityService;
  final RelayService relayService;
  final TorProxyService? torProxyService;

  @visibleForTesting
  final ZapProviderLookup? discoveryLookupOverride;
  @visibleForTesting
  final ZapInvoiceCallbackLookup? callbackLookupOverride;
  @visibleForTesting
  final int Function()? routingGenerationOverride;
  @visibleForTesting
  final bool Function()? isRouteReadyOverride;
  @visibleForTesting
  final DateTime Function()? clockOverride;

  @override
  State<ZapSheet> createState() => _ZapSheetState();
}

class _ZapSheetState extends State<ZapSheet> {
  final _amountController = TextEditingController(text: '100');
  final _commentController = TextEditingController();

  static const _presets = [21, 100, 500, 1000, 5000];

  String _phase = 'form';
  String _status = '';
  String _error = '';
  String _invoice = '';
  int _sats = 0;
  ExternalZapCommitmentKind _commitmentKind =
      ExternalZapCommitmentKind.nip57RequestCommitted;
  ZapExternalRequestControl? _activeControl;

  @override
  void dispose() {
    _activeControl?.cancel();
    _activeControl = null;
    _amountController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  void _cancelLoading() {
    _activeControl?.cancel();
    _activeControl = null;
    if (!mounted) return;
    setState(() {
      _phase = 'form';
      _status = '';
      _error = '';
    });
  }

  Future<void> _startZap() async {
    if (_phase == 'loading') return;

    final sats = int.tryParse(_amountController.text.trim());
    if (sats == null || sats <= 0) {
      setState(() {
        _phase = 'error';
        _error = 'Enter an amount in sats greater than zero.';
      });
      return;
    }

    final comment = _commentController.text.trim();
    final control = ZapExternalRequestControl();
    _activeControl?.cancel();
    _activeControl = control;

    setState(() {
      _phase = 'loading';
      _status = 'Resolving ${widget.recipientLud16}…';
      _error = '';
      _invoice = '';
    });

    try {
      final quote = await acquireExternalWalletZapQuote(
        sats: sats,
        comment: comment,
        recipientLud16: widget.recipientLud16,
        recipientPubkeyHex: widget.recipientPubkeyHex,
        noteEvent: widget.noteEvent,
        relays: widget.relays,
        readActiveSenderPubkey: () async =>
            (await widget.identityService.currentIdentity())?.pubkey,
        signZapRequest: ({required content, required tags}) =>
            widget.identityService.signEvent(
          kind: 9734,
          content: content,
          tags: tags,
        ),
        routing: widget.torProxyService,
        discoveryLookupOverride: widget.discoveryLookupOverride,
        callbackLookupOverride: widget.callbackLookupOverride,
        routingGenerationOverride: widget.routingGenerationOverride,
        isRouteReadyOverride: widget.isRouteReadyOverride,
        clock: widget.clockOverride,
        control: control,
        onStageChanged: (stage) {
          if (!mounted || !identical(_activeControl, control)) return;
          setState(() {
            _status = switch (stage) {
              ExternalZapProgressStage.resolvingAddress =>
                'Resolving ${widget.recipientLud16}…',
              ExternalZapProgressStage.signingRequest => 'Signing zap request…',
              ExternalZapProgressStage.requestingInvoice =>
                'Requesting invoice…',
            };
          });
        },
      );

      if (!mounted || !identical(_activeControl, control)) return;
      _activeControl = null;
      setState(() {
        _phase = 'invoice';
        _invoice = quote.invoice;
        _commitmentKind = quote.commitmentKind;
        _sats = sats;
      });
    } on FormatException catch (error) {
      if (!mounted || !identical(_activeControl, control)) return;
      _activeControl = null;
      if (control.isCancelled) {
        setState(() {
          _phase = 'form';
          _status = '';
        });
        return;
      }
      setState(() {
        _phase = 'error';
        _error = error.message;
      });
    } on PlatformException catch (error) {
      if (!mounted || !identical(_activeControl, control)) return;
      _activeControl = null;
      setState(() {
        _phase = 'error';
        _error = error.code == 'amber_rejected'
            ? 'The zap request was rejected in Amber.'
            : 'Could not sign the zap request on this device.';
      });
    } catch (_) {
      if (!mounted || !identical(_activeControl, control)) return;
      _activeControl = null;
      if (control.isCancelled) {
        setState(() {
          _phase = 'form';
          _status = '';
        });
        return;
      }
      setState(() {
        _phase = 'error';
        _error =
            'Zap invoice request failed. Check your connection and try again.';
      });
    }
  }

  Future<void> _copyInvoice() async {
    if (_invoice.isEmpty || !_strictMainnetBech32.hasMatch(_invoice)) return;
    await Clipboard.setData(ClipboardData(text: _invoice));

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Invoice copied.')),
    );
  }

  Future<void> _openWallet() async {
    if (_invoice.isEmpty || !_strictMainnetBech32.hasMatch(_invoice)) {
      return;
    }
    try {
      final opened = await launchUrl(
        Uri(scheme: 'lightning', path: _invoice),
        mode: LaunchMode.externalApplication,
      );

      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No Lightning wallet found. Copy the invoice.'),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open a wallet.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ResponsiveCenter(
            maxWidth: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_phase == 'form') ...[
                  Text(
                    'Zap ${widget.recipientName}',
                    style: textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.recipientLud16,
                    style: tokens.mono.copyWith(color: tokens.textMuted),
                  ),
                  if (widget.noteEvent != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      widget.noteEvent!.content.length > 120
                          ? '${widget.noteEvent!.content.substring(0, 120)}…'
                          : widget.noteEvent!.content,
                      style: textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in _presets)
                        ChoiceChip(
                          label: Text(
                            '$preset',
                            style: tabularStyle(textTheme.labelMedium),
                          ),
                          selected: _amountController.text.trim() == '$preset',
                          onSelected: (_) {
                            setState(() {
                              _amountController.text = '$preset';
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _amountController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Amount (sats)',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _commentController,
                    maxLines: 2,
                    maxLength: 140,
                    decoration: const InputDecoration(
                      labelText: 'Comment (optional, public)',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Zaps are public. Resolving the address and requesting an '
                    'invoice reveals your IP address (or Tor exit IP when Tor '
                    'is enabled) and signed zap request to the recipient server.',
                    style: textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _startZap,
                      icon: const Icon(Icons.bolt),
                      label: const Text('Get Lightning invoice'),
                    ),
                  ),
                ],
                if (_phase == 'loading') ...[
                  const Center(child: CircularProgressIndicator()),
                  const SizedBox(height: 16),
                  Center(child: Text(_status)),
                  const SizedBox(height: 16),
                  Center(
                    child: OutlinedButton(
                      onPressed: _cancelLoading,
                      child: const Text('Cancel'),
                    ),
                  ),
                ],
                if (_phase == 'invoice') ...[
                  Text(
                    'Pay $_sats sats in your wallet',
                    style: tabularStyle(textTheme.titleLarge),
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: LayoutBuilder(
                      builder: (context, constraints) => MolStrQrBox(
                        data: _invoice,
                        size: math.min(
                          200.0,
                          math.max(120.0, constraints.maxWidth - 24),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    _invoice,
                    style: tokens.mono.copyWith(
                      fontSize: 11.5,
                      color: tokens.textMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _copyInvoice,
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('Copy'),
                      ),
                      FilledButton.icon(
                        onPressed: _openWallet,
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text('Open wallet'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_commitmentKind ==
                      ExternalZapCommitmentKind.providerProxied) ...[
                    Text(
                      'Verified mainnet BOLT11 signature, exact amount, and expiry. '
                      'This provider proxies an upstream wallet description hash '
                      '(zap receipt publication is handled by ${widget.recipientLud16.split('@').last}).',
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.statusWarning,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ] else if (_commitmentKind ==
                      ExternalZapCommitmentKind.standardLnurlPay) ...[
                    Text(
                      'Standard Lightning tip: this address does not advertise '
                      'NIP-57 zap receipts, so payment sends sats directly without '
                      'publishing a Nostr zap receipt.',
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.textMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    'Connected-wallet zap payments remain disabled while automatic '
                    'coordinator and device safety checks are under review. '
                    'MolStr verified the BOLT11 signature, Bitcoin mainnet network, '
                    'exact amount, expiry, and zap-request commitment, which still '
                    'do not authenticate the human recipient. Check the amount and '
                    'recipient details in your external wallet before paying.',
                    style: textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Zap receipt totals and notifications are temporarily unavailable. '
                    'Check your wallet for payment status.',
                    style: textTheme.bodySmall,
                  ),
                ],
                if (_phase == 'error') ...[
                  Icon(Icons.error_outline,
                      size: 40, color: Theme.of(context).colorScheme.error),
                  const SizedBox(height: 12),
                  Text(_error),
                  if ((widget.torProxyService?.config.enabled ?? false) &&
                      (_error.contains('(403)') ||
                          _error.contains('(429)'))) ...[
                    const SizedBox(height: 8),
                    Text(
                      'The provider firewall blocked or rate-limited this Tor exit '
                      'node. Request a New Identity in Orbot to rotate Tor circuits, '
                      'then tap Retry.',
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.textMuted,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () {
                          setState(() {
                            _phase = 'form';
                          });
                        },
                        child: const Text('Back'),
                      ),
                      FilledButton(
                        onPressed: _startZap,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
