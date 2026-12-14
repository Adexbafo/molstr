import 'package:flutter/material.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/guarded_nwc_runtime.dart';
import '../../core/payments/zap_nwc_attempt_journal.dart';
import '../../core/payments/zap_nwc_journal_continuity.dart';

/// Local-only reconciliation. No wallet requests, retries, reset or deletion.
class ZapRecoveryPage extends StatefulWidget {
  const ZapRecoveryPage(
      {super.key, required this.identityService, required this.relayService});
  final IdentityService identityService;
  final RelayService relayService;
  @override
  State<ZapRecoveryPage> createState() => _ZapRecoveryPageState();
}

class _ZapRecoveryPageState extends State<ZapRecoveryPage> {
  final _hash = TextEditingController();
  bool _busy = false;
  String _status = '';
  @override
  void dispose() {
    _hash.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    if (_busy) return;
    final hash = _hash.text.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      setState(() => _status =
          'Enter the 64-character Lightning payment hash, not an invoice or private key.');
      return;
    }
    setState(() => _busy = true);
    try {
      final routing = TorProxyService.activeInstalledService;
      if (routing == null) throw StateError('routing-unavailable');
      final runtime = await GuardedNwcRuntime.obtain(
          identityService: widget.identityService,
          routing: routing,
          relayService: widget.relayService);
      final result =
          await runtime.coordinator.lookupRecordedAttempt(paymentHash: hash);
      if (!mounted) return;
      setState(() {
        if (result.continuityStatus != ZapNwcJournalContinuityStatus.ready) {
          _status =
              'Journal is ${result.continuityStatus.name}. Lookup cannot establish payment status. '
              'Do not reset, delete files or recreate earlier state. Check original wallet history. '
              'This screen does not initialize anything.';
        } else {
          _status = switch (result.lookup?.status) {
            ZapNwcJournalLookupStatus.found =>
              'PERMANENTLY RESERVED — this invoice may have been paid. A journal row is NOT proof of payment or failure. '
                  'Check the original wallet history. Never retry, including after switching wallets. '
                  'Wallet service key: ${result.lookup?.walletPubkey ?? 'unavailable'}.',
            ZapNwcJournalLookupStatus.notFound =>
              'No local record found. This does NOT prove non-payment and is not permission to retry. '
                  'Another app, external wallet, device or rolled-back store may have paid. Check wallet history.',
            _ =>
              'Lookup unavailable. Treat any earlier attempted payment as uncertain; check wallet history.',
          };
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _status =
            'Local journal unavailable. No requests were sent. Check original wallet history; do not retry an uncertain payment.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Wallet-zap recovery')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          const Text('An interrupted response does not mean a payment failed. '
              'Check the wallet that handled the original attempt. '
              'This tool only reads the local attempt journal. It never contacts a wallet, '
              'retries, clears reservations, or resets continuity state. '
              'Even successful attempts remain reserved. Full-device rollback is not locally detectable.'),
          TextField(
              controller: _hash,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 64,
              decoration: const InputDecoration(
                  labelText: 'Lightning payment hash (hex)')),
          FilledButton(
              onPressed: _busy ? null : _lookup,
              child: const Text('Read local record')),
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 16),
                child: SelectableText(_status)),
        ]),
      );
}
