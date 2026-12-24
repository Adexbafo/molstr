import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:molstr_bolt11/molstr_bolt11.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/guarded_nwc_runtime.dart';
import '../../core/payments/nwc_store.dart';
import '../../core/payments/zap_nwc_journal_continuity.dart';
import '../../core/payments/zap_observed_profiles.dart';
import '../../core/payments/zap_outgoing_payment_coordinator.dart';
import '../../core/payments/zap_sqlite_library.dart';

/// Explicit review → one irreversible pay action. Independent of the external
/// invoice screen: never pays an invoice that has been exposed to another wallet.
class ConnectedZapSheet extends StatefulWidget {
  const ConnectedZapSheet(
      {super.key,
      required this.target,
      required this.relays,
      required this.identityService,
      required this.relayService,
      required this.routing});
  final NostrEvent target;
  final List<String> relays;
  final IdentityService identityService;
  final RelayService relayService;
  final TorProxyService routing;
  @override
  State<ConnectedZapSheet> createState() => _ConnectedZapSheetState();
}

class _ConnectedZapSheetState extends State<ConnectedZapSheet>
    with WidgetsBindingObserver {
  final _amount = TextEditingController(text: '100');
  final _store = NwcStore();
  bool _busy = false;
  bool _spent = false;
  bool _consent = false;
  bool _foreground = true;
  bool _provisioning = false;
  bool _contextRetired = false;
  final _reviewInvalidated = ValueNotifier<bool>(false);
  late final List<String> _initialRelays;
  int _generation = 0;
  String _status = '';
  OutgoingZapAction? _action;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialRelays = List<String>.unmodifiable(widget.relays);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    widget.routing.addRoutingListener(_routeChanged);
  }

  void _retireContext({bool focusInterrupted = false}) {
    _generation++;
    _contextRetired = true;
    _consent = false;
    _reviewInvalidated.value = true;
    _action?.cancel();
    if (mounted) {
      setState(() => _status = _spent
          ? 'Payment context changed after an attempt started. Check the original '
              'wallet history; cancellation cannot undo a request already sent. '
              'Do NOT repeat this payment. Close and review again only for a different payment.'
          : focusInterrupted
              ? 'Payment review expired when the app lost focus. No wallet payment request was sent. Close and review again.'
              : 'Payment review context changed. Close and review again.');
    }
  }

  void _routeChanged() => _retireContext();

  @override
  void didUpdateWidget(covariant ConnectedZapSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.routing, widget.routing)) {
      oldWidget.routing.removeRoutingListener(_routeChanged);
      widget.routing.addRoutingListener(_routeChanged);
    }
    if (oldWidget.target.id != widget.target.id ||
        oldWidget.target.pubkey != widget.target.pubkey ||
        !listEquals(_initialRelays, widget.relays) ||
        !identical(oldWidget.identityService, widget.identityService) ||
        !identical(oldWidget.relayService, widget.relayService) ||
        !identical(oldWidget.routing, widget.routing)) {
      _retireContext();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // Before dispatch, losing focus permanently expires this review, even if
    // the app resumes before an awaited read or dialog callback completes.
    // Once spent, Amber may legitimately open a signing activity. Do not cancel
    // that transition or interrupt backend classification of an uncertain send.
    if (!_foreground && !_spent && (_busy || _consent)) {
      _retireContext(focusInterrupted: true);
    } else if (state == AppLifecycleState.detached) {
      _generation++;
      _action?.cancel();
    }
  }

  @override
  void dispose() {
    _generation++;
    _action?.cancel();
    _amount.dispose();
    _reviewInvalidated.dispose();
    widget.routing.removeRoutingListener(_routeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _pay() async {
    if (_busy || _spent || _contextRetired || !_consent || !_foreground) return;
    // A caller may mutate a shared list without rebuilding the parent first.
    if (!listEquals(_initialRelays, widget.relays)) {
      _retireContext();
      return;
    }
    final sats = int.tryParse(_amount.text.trim());
    if (sats == null || sats < 1 || sats > 2100000000000000) {
      setState(() => _status = 'Enter a positive whole-satoshi amount.');
      return;
    }
    if (widget.relays.isEmpty || widget.relays.length > 8) {
      setState(() => _status = 'Use between one and eight configured relays.');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Preparing local safeguards and signed profile review…';
    });
    final generation = ++_generation;
    final identityService = widget.identityService;
    final relayService = widget.relayService;
    final routing = widget.routing;
    final target = widget.target;
    final configuredRelays = List<String>.unmodifiable(widget.relays);
    final signerGeneration = identityService.mutationGeneration;
    final walletGeneration = _store.mutationGeneration;
    final routeGeneration = routing.routingGeneration;
    final reviewedAt = Stopwatch()..start();
    var contextInvalidated = false;
    bool current() {
      if (contextInvalidated) return false;
      try {
        if (mounted &&
            !_contextRetired &&
            generation == _generation &&
            identical(identityService, widget.identityService) &&
            identical(relayService, widget.relayService) &&
            identical(routing, widget.routing) &&
            target.id == widget.target.id &&
            target.pubkey == widget.target.pubkey &&
            listEquals(configuredRelays, widget.relays) &&
            _foreground &&
            !identityService.isMutatingCredentials &&
            !_store.isMutatingCredentials &&
            identityService.mutationGeneration == signerGeneration &&
            _store.mutationGeneration == walletGeneration &&
            routing.routingGeneration == routeGeneration &&
            routing.isInstalled &&
            (!routing.config.enabled || routing.isSupported) &&
            reviewedAt.elapsed < const Duration(minutes: 2)) {
          return true;
        }
      } catch (_) {
        // Unavailable platform/scope readers cannot renew a reviewed action.
      }
      // Do not notify here: this predicate also runs during dialog builds.
      // Queue restoration alone must not revive approval from this review.
      contextInvalidated = true;
      return false;
    }

    try {
      if (!current()) return;
      if (probeBolt11NativeRuntime() != Bolt11NativeRuntimeStatus.ready ||
          probeZapSqliteRuntime() != ZapSqliteRuntimeStatus.ready) {
        throw StateError(
            'Native signature verifier or SQLite unavailable. Nothing was sent.');
      }
      final identity = await identityService.currentIdentity();
      if (!current() || identity == null) return;
      final wallet = await _store.load(identity.pubkey);
      if (!current()) return;
      if (wallet == null) {
        throw StateError('Connect an NWC wallet in Wallet first.');
      }
      final runtime = await GuardedNwcRuntime.obtain(
          identityService: identityService,
          routing: routing,
          relayService: relayService);
      if (!current()) return;
      var opened = await runtime.continuity.openExisting();
      if (!current()) return;
      if (opened.status == ZapNwcJournalContinuityStatus.uninitialized) {
        _provisioning = true;
        if (!mounted) {
          return;
        }
        final yes = await showDialog<bool>(
            context: context,
            builder: (context) => ValueListenableBuilder<bool>(
                valueListenable: _reviewInvalidated,
                builder: (context, invalidated, child) => AlertDialog(
                      title:
                          const Text('Initialize wallet-zap safety journal?'),
                      content: Text(
                          '${invalidated ? 'This review expired. Cancel, close and review again.\n\n' : ''}'
                          'Only confirm on a genuinely new installation with no earlier wallet-zap state. '
                          'This creates a permanent local attempt journal and secure-storage continuity anchor. '
                          'Do not delete, reset or restore older copies of either. Full-device rollback cannot be detected. '
                          'Missing or mismatched existing state blocks payments; there is no reset button. '
                          'This step does not pay anything.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('Cancel')),
                        FilledButton(
                            onPressed: invalidated || !current()
                                ? null
                                : () {
                                    if (current()) Navigator.pop(context, true);
                                  },
                            child: const Text('New installation: initialize'))
                      ],
                    )));
        _provisioning = false;
        if (yes != true || !current()) return;
        opened = await runtime.continuity.provisionFirstTime();
      }
      if (!current()) return;
      if (opened.status != ZapNwcJournalContinuityStatus.ready) {
        throw StateError(
            'Safety journal unavailable or continuity broken. Payments blocked. Do not delete/reset its files.');
      }
      final query = await relayService.queryEvents({
        'kinds': [0],
        'authors': [target.pubkey],
        'limit': 32,
      }, configuredRelays).timeout(const Duration(seconds: 28));
      if (!current()) return;
      if (!query.reachedRelay) {
        throw StateError('No relay answered. Nothing was paid.');
      }
      final selected = await selectObservedZapProfiles(
          authors: {target.pubkey}, observed: query.events);
      final profileEvent = selected.profiles[target.pubkey];
      if (!current() ||
          !selected.inputWithinLimits ||
          selected.blockedAuthors.isNotEmpty ||
          profileEvent == null) {
        throw StateError(
            'No usable verified recipient profile. Nothing was paid.');
      }
      final profile = ProfileMetadata.fromKind0(profileEvent);
      if (profile?.lud16 == null ||
          profile!.lud16!.isEmpty ||
          !await runtime.coordinator.recordObservedProfile(profileEvent)) {
        throw StateError(
            'Recipient Lightning address unavailable or profile changed. Nothing was paid.');
      }
      if (!current()) return;

      if (!mounted) {
        return;
      }
      final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => ValueListenableBuilder<bool>(
              valueListenable: _reviewInvalidated,
              builder: (context, invalidated, child) => AlertDialog(
                    title: Text('Pay $sats sats once?'),
                    content: Text(
                        '${invalidated ? 'This review expired. Cancel, close and review again.\n\n' : ''}'
                        'Recipient key: ${target.pubkey}\n'
                        'Signed profile address: ${profile.lud16}\n'
                        'Wallet service key: ${wallet.walletPubkey}\n\n'
                        'This sends an irreversible payment request using your connected wallet. '
                        'Relays may withhold newer profiles; a signed address is not proof of a human identity. '
                        'The provider and wallet learn payment details. Only an invoice committing the signed zap request is accepted. '
                        'If the response is lost, payment may still occur. Never retry an uncertain payment; check wallet history. '
                        'A response/preimage is a wallet assertion, not an automatic badge or independent settlement proof.'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('Cancel')),
                      FilledButton(
                          onPressed: invalidated || !current()
                              ? null
                              : () {
                                  if (current()) Navigator.pop(context, true);
                                },
                          child: Text('Pay $sats sats once'))
                    ],
                  )));
      if (confirmed != true || !current()) return;
      final active = await identityService.currentIdentity();
      if (!current() || active?.pubkey != identity.pubkey) return;
      _action = runtime.coordinator.issueAction();
      setState(() {
        _spent = true;
        _status =
            'One attempt in progress. Closing cannot undo a payment already sent.';
      });
      final outcome = await runtime.coordinator.execute(
          _action!,
          OutgoingZapPaymentRequest(
            target: target,
            configuredRelays: List.of(configuredRelays),
            amountMsats: sats * 1000,
            expectedSenderPubkey: identity.pubkey,
            expectedRecipientProfile: profileEvent,
            overallTimeout: const Duration(seconds: 90),
            relayProfileTimeout: const Duration(seconds: 15),
            callbackTimeout: const Duration(seconds: 15),
            walletResponseTimeout: const Duration(seconds: 30),
          ));
      // Keep an old attempt's result from being attributed to a replacement
      // recipient/service. Its coordinator still classifies the original work.
      if (!mounted || _contextRetired) return;
      setState(() => _status = switch (outcome.status) {
            OutgoingZapPaymentStatus.matchingPreimageObserved =>
              'Wallet returned an authenticated matching preimage. Check wallet history. This is not an automatic receipt badge.',
            OutgoingZapPaymentStatus.unknownOutcome =>
              'UNKNOWN OUTCOME — the wallet may have paid or a local reservation may exist without a send. Do NOT retry, generate another invoice or switch wallets to repeat this payment. Check the original wallet history. Any recorded reservation remains permanent; unavailable local state is not permission to retry.',
            OutgoingZapPaymentStatus.duplicateBlocked =>
              'Duplicate attempt blocked. Do NOT retry. Check the original wallet history.',
            OutgoingZapPaymentStatus.stoppedBeforeReservation =>
              'Stopped before payment reservation/publication (${outcome.stopReason?.name ?? 'unavailable'}). No wallet payment request was sent by this attempt.',
            OutgoingZapPaymentStatus.alreadyUsed =>
              'This action was already consumed. No repeat was sent.',
          });
    } catch (error) {
      if (mounted && !_contextRetired) {
        setState(() => _status = _spent
            ? 'Payment outcome unavailable. Treat as UNKNOWN. Do NOT retry; check wallet history.'
            : error is StateError
                ? error.message
                : 'Review unavailable. No wallet payment request was sent.');
      }
    } finally {
      _provisioning = false;
      // Predicate observations during a build must not synchronously notify.
      // Once this review unwinds, make its terminal state explicit. Do not
      // overwrite classification of an already-started payment attempt.
      if (mounted && !_spent && contextInvalidated && !_contextRetired) {
        _retireContext();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(
            24, 24, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              const Text('Guarded connected-wallet zap',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              const Text(
                  'Opt-in, single-attempt NWC payment. Review fetches a signed recipient profile from your configured relays, then asks for final payment confirmation. '
                  'Do not use this if an external-wallet invoice for the same payment is already pending. '
                  'Never retry an uncertain payment. A lost reply does not mean it failed.'),
              TextField(
                  controller: _amount,
                  enabled: !_busy && !_spent && !_contextRetired,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Whole satoshis')),
              CheckboxListTile(
                  value: _consent,
                  onChanged: _busy || _spent || _contextRetired
                      ? null
                      : (v) => setState(() => _consent = v ?? false),
                  title: const Text(
                      'I understand the privacy and no-retry rules. No external invoice for this payment is pending.')),
              FilledButton(
                  onPressed: !_busy && !_spent && !_contextRetired && _consent
                      ? _pay
                      : null,
                  child: Text(_busy
                      ? (_provisioning ? 'Journal confirmation…' : 'Working…')
                      : 'Review connected-wallet zap')),
              if (_busy) const LinearProgressIndicator(),
              if (_status.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(_status)),
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close')),
            ])),
      );
}
