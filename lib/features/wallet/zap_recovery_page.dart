import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/nwc_store.dart';
import '../../core/payments/zap_nwc_attempt_journal.dart';
import '../../core/payments/zap_nwc_journal_continuity.dart';
import '../../core/payments/zap_recovery_reader.dart';

/// Installation-wide, local-only reconciliation. No signer/wallet credential
/// reads, payment runtime, network requests, retries, reset or deletion.
class ZapRecoveryPage extends StatefulWidget {
  const ZapRecoveryPage(
      {super.key, required this.identityService, required this.relayService});
  // Retained to fence the caller's context, never used for signing or relay IO.
  final IdentityService identityService;
  final RelayService relayService;
  @override
  State<ZapRecoveryPage> createState() => _ZapRecoveryPageState();
}

class _ZapRecoveryPageState extends State<ZapRecoveryPage>
    with WidgetsBindingObserver {
  final _hash = TextEditingController();
  final _store = NwcStore();
  bool _busy = false;
  bool _foreground = true;
  int _generation = 0;
  String _inputText = '';
  String _status = '';
  _RecoveryContext? _context;
  ZapRecoveryReadResult? _result;

  static const _contextChanged =
      'Recovery context changed. The previous view was cleared. Enter the payment hash and read again. '
      'This does not cancel a payment or clear a reservation. Check original wallet history; do not retry an uncertain payment.';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _hash.addListener(_inputChanged);
  }

  bool _current(_RecoveryContext context) =>
      mounted &&
      _foreground &&
      context.generation == _generation &&
      identical(context.identity, widget.identityService) &&
      identical(context.relay, widget.relayService) &&
      !context.identity.isMutatingCredentials &&
      context.identity.mutationGeneration == context.identityGeneration &&
      !_store.isMutatingCredentials &&
      _store.mutationGeneration == context.walletGeneration &&
      _hash.text.trim().toLowerCase() == context.paymentHash;

  void _invalidate({bool clearInput = false, String message = ''}) {
    _generation++;
    _context = null;
    _result = null;
    if (clearInput) {
      _inputText = '';
      _hash.clear();
    }
    if (mounted) setState(() => _status = message);
    // A local read already started may finish. Keep busy until it settles,
    // never queue another read or let its old completion restore the view.
  }

  void _inputChanged() {
    if (_hash.text == _inputText) {
      return; // Selection-only changes are harmless.
    }
    _inputText = _hash.text;
    _invalidate();
  }

  @override
  void didUpdateWidget(covariant ZapRecoveryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.identityService, widget.identityService) ||
        !identical(oldWidget.relayService, widget.relayService) ||
        (_context != null && !_current(_context!))) {
      _invalidate(clearInput: true, message: _contextChanged);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _invalidate(clearInput: true, message: _contextChanged);
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _hash.removeListener(_inputChanged);
    _hash.dispose();
    super.dispose();
  }

  void _discardIfStale(_RecoveryContext context) {
    // Do not erase a new user-entered query when an older read finishes.
    if (mounted && context.generation == _generation) {
      _invalidate(clearInput: true, message: _contextChanged);
    }
  }

  Future<void> _lookup() async {
    if (!mounted || _busy || !_foreground) return;
    final hash = _hash.text.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      setState(() => _status =
          'Enter the 64-character Lightning payment hash, not an invoice or private key.');
      return;
    }
    final snapshot =
        _RecoveryContext(widget, hash, _generation, _store.mutationGeneration);
    if (!_current(snapshot)) {
      _discardIfStale(snapshot);
      return;
    }
    setState(() {
      _busy = true;
      _status = '';
      _result = null;
      _context = snapshot;
    });
    try {
      final result = await readLocalZapRecoveryRecord(hash);
      if (!_current(snapshot)) {
        _discardIfStale(snapshot);
        return;
      }
      if (result == null || result.paymentHash != hash) {
        setState(() => _status =
            'Local lookup unavailable. Check original wallet history; do not retry an uncertain payment.');
        return;
      }
      setState(() => _result = result);
    } catch (_) {
      if (_current(snapshot)) {
        setState(() => _status =
            'Local journal unavailable. No network requests were sent. Check original wallet history; do not retry an uncertain payment.');
      } else {
        _discardIfStale(snapshot);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _describe(ZapRecoveryReadResult result) {
    final prefix = 'Reviewed payment hash: ${result.paymentHash}\n\n';
    if (result.continuityStatus != ZapNwcJournalContinuityStatus.ready) {
      return '${prefix}Journal is ${result.continuityStatus.name}. Lookup cannot establish payment status. '
          'Do not reset, delete files or recreate earlier state. Check original wallet history. '
          'This screen does not initialize anything.';
    }
    return prefix +
        switch (result.lookup?.status) {
          ZapNwcJournalLookupStatus.found =>
            'PERMANENTLY RESERVED — this invoice may have been paid. A journal row is NOT proof of payment or failure. '
                'Check the original wallet history. Never retry, including after switching wallets. '
                'Recorded wallet service key: ${result.lookup?.walletPubkey ?? 'unavailable'}. '
                'This is not proof of ownership by the active account.',
          ZapNwcJournalLookupStatus.notFound =>
            'No local record found. This does NOT prove non-payment and is not permission to retry. '
                'Another app, external wallet, device or rolled-back store may have paid. Check wallet history.',
          _ =>
            'Lookup unavailable. Treat any earlier attempted payment as uncertain; check wallet history.',
        };
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final visibleResult =
        result != null && _context != null && _current(_context!);
    return Scaffold(
      appBar: AppBar(title: const Text('Wallet-zap recovery')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        const Text(
            'This installation’s shared journal covers attempts across accounts and wallets. '
            'It is not a lookup against the active account or connected wallet. '
            'An interrupted response does not mean a payment failed. Check the wallet that handled the original attempt. '
            'This tool only reads the local attempt journal. It never contacts a wallet, retries, clears reservations, '
            'or resets continuity state. Even successful attempts remain reserved. Full-device rollback is not locally detectable.'),
        TextField(
          controller: _hash,
          enabled: _foreground,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          maxLength: 64,
          // Do not turn an overlong pasted value into a different valid hash.
          maxLengthEnforcement: MaxLengthEnforcement.none,
          decoration:
              const InputDecoration(labelText: 'Lightning payment hash (hex)'),
        ),
        FilledButton(
            onPressed: _busy || !_foreground ? null : _lookup,
            child: const Text('Read local record')),
        TextButton(
            onPressed: () => _invalidate(
                clearInput: true,
                message:
                    'View cleared only. The permanent journal and continuity anchor are unchanged.'),
            child: const Text('Clear view')),
        if (_busy) const LinearProgressIndicator(),
        if (visibleResult)
          Padding(
              padding: const EdgeInsets.only(top: 16),
              child: SelectableText(_describe(result)))
        else if (_status.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 16),
              child: SelectableText(_status)),
      ]),
    );
  }
}

class _RecoveryContext {
  _RecoveryContext(ZapRecoveryPage widget, this.paymentHash, this.generation,
      this.walletGeneration)
      : identity = widget.identityService,
        relay = widget.relayService,
        identityGeneration = widget.identityService.mutationGeneration;
  final IdentityService identity;
  final RelayService relay;
  final String paymentHash;
  final int generation;
  final int identityGeneration;
  final int walletGeneration;
}
