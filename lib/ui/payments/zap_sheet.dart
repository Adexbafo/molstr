import 'dart:async';

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/payments/lnurl.dart';
import '../../core/payments/zap_external_handoff.dart';
import '../../core/payments/zap_outgoing_invoice_inspection.dart';
import '../../core/payments/zap_provider_https.dart';
import '../../core/payments/zap_provider_resolver.dart';
import '../../core/payments/zap_service.dart';
import 'connected_zap_sheet.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_qr_box.dart';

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
    @visibleForTesting this.openWallet,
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
  @visibleForTesting
  final Future<bool> Function(Uri uri)? openWallet;

  @override
  State<ZapSheet> createState() => _ZapSheetState();
}

class _ZapSheetState extends State<ZapSheet> with WidgetsBindingObserver {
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
  ExternalZapHandoff? _handoff;
  Timer? _invoiceTimer;
  bool _handoffBusy = false;
  bool _walletLaunchAttempted = false;
  // Choosing a connected flow permanently retires this external sheet, even
  // when a recipient/service rebuild occurs while the nested sheet is open.
  // Its outcome is independent of this parent's mutable presentation phase.
  bool _connectedFlowOpened = false;
  bool _acceptUnboundInvoice = false;
  bool _checkingInvoiceAccount = false;
  bool _foreground = true;
  int? _invoiceIdentityGeneration;
  bool Function()? _invoiceContextCurrent;

  int _routingGeneration() =>
      widget.routingGenerationOverride?.call() ??
      widget.torProxyService?.routingGeneration ??
      -1;

  bool _routeReady() =>
      widget.isRouteReadyOverride?.call() ??
      (widget.torProxyService != null &&
          widget.torProxyService!.isInstalled &&
          (!widget.torProxyService!.config.enabled ||
              widget.torProxyService!.isSupported));

  bool get _manualInvoiceAllowed =>
      _foreground &&
      _phase == 'invoice' &&
      !_connectedFlowOpened &&
      _invoiceContextCurrent?.call() == true &&
      !_walletLaunchAttempted &&
      !widget.identityService.isMutatingCredentials &&
      widget.identityService.mutationGeneration == _invoiceIdentityGeneration &&
      _handoff?.isCurrent == true &&
      (_commitmentKind != ExternalZapCommitmentKind.providerProxied ||
          _acceptUnboundInvoice);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didUpdateWidget(covariant ZapSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recipientName != widget.recipientName ||
        oldWidget.recipientLud16 != widget.recipientLud16 ||
        oldWidget.recipientPubkeyHex != widget.recipientPubkeyHex ||
        oldWidget.noteEvent?.id != widget.noteEvent?.id ||
        oldWidget.relays.join('\n') != widget.relays.join('\n') ||
        oldWidget.identityService != widget.identityService ||
        oldWidget.relayService != widget.relayService ||
        oldWidget.torProxyService != widget.torProxyService) {
      _activeControl?.cancel();
      _activeControl = null;
      _handoff?.invalidate();
      _invoiceTimer?.cancel();
      _invoice = '';
      if (!_walletLaunchAttempted && !_connectedFlowOpened) _phase = 'form';
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // Inactive-only focus interruptions also retire a displayed invoice and
    // any confirmation. Loading/signing is not cancelled: Amber may open an
    // activity, but no completed quote may be exposed while non-foreground.
    if (!_foreground && _phase == 'invoice') _invalidateInvoice();
  }

  void _invalidateInvoice() {
    _handoff?.invalidate();
    _invoiceTimer?.cancel();
    _invoiceTimer = null;
    if (!mounted || _phase != 'invoice') return;
    setState(() {
      _phase = 'error';
      _invoice = '';
      _error =
          'Invoice expired or payment context changed. Check your wallet history before requesting another invoice. MolStr does not know whether a payment was made.';
    });
  }

  Future<bool> _checkHandoff(ExternalZapHandoff handoff) async {
    if (!_manualInvoiceAllowed || !identical(handoff, _handoff)) return false;
    try {
      final sender = (await widget.identityService.currentIdentity())?.pubkey;
      if (!mounted || !identical(handoff, _handoff)) return false;
      if (!handoff.permitsSender(sender)) {
        _invalidateInvoice();
        return false;
      }
      return _manualInvoiceAllowed;
    } catch (_) {
      _invalidateInvoice();
      return false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _invoiceTimer?.cancel();
    _handoff?.invalidate();
    _activeControl?.cancel();
    _activeControl = null;
    _amountController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  void _cancelLoading() {
    if (_walletLaunchAttempted || _handoffBusy || _phase != 'loading') return;
    _activeControl?.cancel();
    _activeControl = null;
    if (!mounted) return;
    setState(() {
      _phase = 'form';
      _status = '';
      _error = '';
    });
  }

  Future<void> _openConnected() async {
    final target = widget.noteEvent;
    final routing = widget.torProxyService;
    if (_handoffBusy ||
        _connectedFlowOpened ||
        _walletLaunchAttempted ||
        !_foreground ||
        _phase != 'form' ||
        target == null ||
        target.kind != 1 ||
        target.pubkey != widget.recipientPubkeyHex ||
        routing == null) {
      return;
    }
    // An external invoice must never coexist with a connected-wallet attempt.
    _activeControl?.cancel();
    _handoff?.invalidate();
    _invoiceTimer?.cancel();
    setState(() {
      _connectedFlowOpened = true;
      _phase = 'connected';
      _invoice = '';
    });
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ConnectedZapSheet(
          target: target,
          relays: List.of(widget.relays),
          identityService: widget.identityService,
          relayService: widget.relayService,
          routing: routing),
    );
  }

  Future<void> _startZap() async {
    if (!_foreground ||
        _connectedFlowOpened ||
        _handoffBusy ||
        _walletLaunchAttempted ||
        (_phase != 'form' && _phase != 'error')) {
      return;
    }

    final sats = int.tryParse(_amountController.text.trim());
    if (sats == null || sats <= 0) {
      setState(() {
        _phase = 'error';
        _error = 'Enter an amount in sats greater than zero.';
      });
      return;
    }

    _invoiceTimer?.cancel();
    _handoff?.invalidate();
    _handoff = null;
    _acceptUnboundInvoice = false;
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

    // Freeze consent context before the first account read. Stage callbacks
    // below gate new provider/signing work, not only eventual invoice display.
    final identity = widget.identityService;
    final identityGeneration = identity.mutationGeneration;
    final recipientName = widget.recipientName;
    final recipientAddress = widget.recipientLud16;
    final recipientPubkey = widget.recipientPubkeyHex;
    final note = widget.noteEvent;
    final relays = List<String>.unmodifiable(widget.relays);
    final relayService = widget.relayService;
    final routing = widget.torProxyService;
    final discovery = widget.discoveryLookupOverride;
    final callback = widget.callbackLookupOverride;
    final routeGenerationReader = widget.routingGenerationOverride;
    final routeReadyReader = widget.isRouteReadyOverride;
    final clock = widget.clockOverride;
    late final int generation;
    var contextInvalidated = false;
    String? expectedSender;
    const contextError = 'Account, recipient or network context changed during '
        'the invoice request. Review the details before explicitly trying again. '
        'No new request is started automatically.';
    Never stopObsoleteRequest() {
      contextInvalidated = true;
      control.cancel();
      throw const FormatException(contextError);
    }

    bool requestContextCurrent() {
      if (contextInvalidated) return false;
      try {
        if (mounted &&
            identical(identity, widget.identityService) &&
            !identity.isMutatingCredentials &&
            identity.mutationGeneration == identityGeneration &&
            recipientName == widget.recipientName &&
            recipientAddress == widget.recipientLud16 &&
            recipientPubkey == widget.recipientPubkeyHex &&
            note?.id == widget.noteEvent?.id &&
            relays.join('\n') == widget.relays.join('\n') &&
            identical(relayService, widget.relayService) &&
            identical(routing, widget.torProxyService) &&
            discovery == widget.discoveryLookupOverride &&
            callback == widget.callbackLookupOverride &&
            _routeReady() &&
            _routingGeneration() == generation) {
          return true;
        }
      } catch (_) {
        // An unavailable route/scope reader is a failed observation too.
      }
      // A failed observation retires this acquisition/display revision even
      // before the timer runs. Restoring a shared list, callback or temporary
      // credential state cannot renew QR/copy/launch authority.
      contextInvalidated = true;
      return false;
    }

    void ensureRequestCurrent() {
      if (!identical(_activeControl, control) ||
          control.isCancelled ||
          !requestContextCurrent()) {
        stopObsoleteRequest();
      }
    }

    Future<String?> readSender() async {
      ensureRequestCurrent();
      final active = (await identity.currentIdentity())?.pubkey;
      ensureRequestCurrent();
      if (expectedSender != null && active != expectedSender) {
        stopObsoleteRequest();
      }
      return active;
    }

    void finishCancelledRequest() {
      setState(() {
        _phase = contextInvalidated ? 'error' : 'form';
        _status = '';
        _error = contextInvalidated ? contextError : '';
      });
    }

    try {
      generation = _routingGeneration();
      if (!_routeReady()) {
        throw const FormatException('Secure network routing is unavailable.');
      }
      if (identity.isMutatingCredentials) {
        throw const FormatException(
            'Account credentials are changing. Review again.');
      }
      final sender = await readSender();
      ensureRequestCurrent();
      expectedSender = sender;
      if (sender == null) {
        throw const FormatException('Connect a key in Profile to zap.');
      }
      final quote = await acquireExternalWalletZapQuote(
        sats: sats,
        comment: comment,
        recipientLud16: recipientAddress,
        recipientPubkeyHex: recipientPubkey,
        noteEvent: note,
        relays: relays,
        readActiveSenderPubkey: readSender,
        signZapRequest: ({required content, required tags}) async {
          // Do not open a signer using the context of an obsolete discovery.
          await readSender();
          ensureRequestCurrent();
          final event = await identity.signEvent(
              kind: 9734, content: content, tags: tags);
          // Signing may have opened Amber or waited on a remote signer. Never
          // disclose its completed result to a provider after context changes.
          ensureRequestCurrent();
          await readSender();
          ensureRequestCurrent();
          return event;
        },
        routing: routing,
        discoveryLookupOverride: discovery,
        callbackLookupOverride: callback,
        routingGenerationOverride: routeGenerationReader,
        isRouteReadyOverride: routeReadyReader,
        clock: clock,
        control: control,
        onStageChanged: (stage) {
          ensureRequestCurrent();
          setState(() {
            _status = switch (stage) {
              ExternalZapProgressStage.resolvingAddress =>
                'Resolving $recipientAddress…',
              ExternalZapProgressStage.signingRequest => 'Signing zap request…',
              ExternalZapProgressStage.requestingInvoice =>
                'Requesting invoice…',
            };
          });
        },
      );
      ensureRequestCurrent();

      if (!mounted || !identical(_activeControl, control)) return;
      final handoff = ExternalZapHandoff(
        invoice: quote.invoice,
        amountMsats: satsToMsats(sats),
        senderPubkey: sender,
        routingGeneration: generation,
        readRoutingGeneration: _routingGeneration,
        isRouteReady: _routeReady,
        clock: clock,
      );
      final currentSender = await readSender();
      ensureRequestCurrent();
      if (!mounted || !identical(_activeControl, control)) return;
      if (!_foreground ||
          identity != widget.identityService ||
          identity.isMutatingCredentials ||
          identity.mutationGeneration != identityGeneration ||
          !handoff.permitsSender(currentSender)) {
        throw const FormatException(
            'Account or routing changed before invoice display.');
      }
      _activeControl = null;
      _handoff = handoff;
      _invoiceIdentityGeneration = identityGeneration;
      // Preserve the acquisition snapshot after _activeControl is released.
      // Comparing oldWidget.relays is insufficient if the caller edits the
      // same list in place. Copy, QR exposure and launch all use this fence.
      _invoiceContextCurrent = requestContextCurrent;
      // Check the immutable invoice locally; never poll a provider for payment
      // status or infer settlement from opening a wallet.
      _invoiceTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (!requestContextCurrent() ||
            identity.isMutatingCredentials ||
            identity.mutationGeneration != identityGeneration ||
            !handoff.isCurrent) {
          _invalidateInvoice();
          return;
        }
        if (_checkingInvoiceAccount) return;
        _checkingInvoiceAccount = true;
        try {
          final current = (await identity.currentIdentity())?.pubkey;
          if (mounted &&
              identical(handoff, _handoff) &&
              !handoff.permitsSender(current)) {
            _invalidateInvoice();
          }
        } catch (_) {
          if (mounted && identical(handoff, _handoff)) _invalidateInvoice();
        } finally {
          _checkingInvoiceAccount = false;
        }
      });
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
        finishCancelledRequest();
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
        finishCancelledRequest();
        return;
      }
      setState(() {
        _phase = 'error';
        _error =
            'Zap invoice request failed. Check your connection and try again.';
      });
    }
  }

  Future<void> _copyInvoice(ExternalZapHandoff? handoff) async {
    if (_handoffBusy ||
        handoff == null ||
        !identical(handoff, _handoff) ||
        !_manualInvoiceAllowed) {
      return;
    }
    final identity = widget.identityService;
    final mutation = identity.mutationGeneration;
    bool current() =>
        mounted &&
        identity == widget.identityService &&
        !identity.isMutatingCredentials &&
        identity.mutationGeneration == mutation &&
        identical(handoff, _handoff) &&
        _manualInvoiceAllowed;
    if (!current()) return;
    setState(() => _handoffBusy = true);
    try {
      if (!await _checkHandoff(handoff) || !current()) return;
      await Clipboard.setData(ClipboardData(text: handoff.invoice));
      if (!current() || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'Invoice copied. Other apps may read the clipboard; clear it after use.'),
      ));
    } catch (_) {
      if (current() && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Could not copy the invoice. No wallet handoff was attempted.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _handoffBusy = false);
    }
  }

  Future<void> _openWallet(ExternalZapHandoff? handoff) async {
    if (_handoffBusy ||
        handoff == null ||
        !identical(handoff, _handoff) ||
        !_manualInvoiceAllowed) {
      return;
    }
    final identity = widget.identityService;
    final mutation = identity.mutationGeneration;
    final relayService = widget.relayService;
    final name = widget.recipientName;
    final address = widget.recipientLud16;
    final pubkey = widget.recipientPubkeyHex;
    final noteId = widget.noteEvent?.id;
    final relays = List<String>.of(widget.relays);
    final commitment = _commitmentKind;
    bool sameContext() =>
        mounted &&
        relayService == widget.relayService &&
        identity == widget.identityService &&
        !identity.isMutatingCredentials &&
        identity.mutationGeneration == mutation &&
        identical(handoff, _handoff) &&
        name == widget.recipientName &&
        address == widget.recipientLud16 &&
        pubkey == widget.recipientPubkeyHex &&
        noteId == widget.noteEvent?.id &&
        relays.join('\n') == widget.relays.join('\n');
    bool current() =>
        sameContext() &&
        _foreground &&
        !_walletLaunchAttempted &&
        _manualInvoiceAllowed;
    if (!current()) return;
    setState(() => _handoffBusy = true);
    try {
      if (!await _checkHandoff(handoff) || !current()) return;
      if (!mounted) return;
      final allowed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Open external Lightning wallet?'),
          content: SingleChildScrollView(
              child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                  'Verify the recipient, amount and fees in your wallet before paying. '
                  'Opening a wallet is not proof of payment. The external wallet is outside MolStr’s Tor routing.'),
              const SizedBox(height: 12),
              Text('Recipient: $name'),
              SelectableText(address),
              SelectableText('Recipient public key: $pubkey'),
              Text('Amount: ${handoff.amountMsats ~/ 1000} sats'),
              if (noteId != null) SelectableText('Note: $noteId'),
              const SizedBox(height: 8),
              Text(switch (commitment) {
                ExternalZapCommitmentKind.nip57RequestCommitted =>
                  'Request-committed invoice. This does not authenticate the human recipient.',
                ExternalZapCommitmentKind.providerProxied =>
                  'Provider-proxied invoice: not committed to the signed zap request. Independently verify the recipient.',
                ExternalZapCommitmentKind.standardLnurlPay =>
                  'Standard Lightning tip: no Nostr zap receipt is promised.',
              }),
              const SizedBox(height: 8),
              const Text('Full invoice'),
              SelectableText(handoff.invoice),
            ],
          )),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Open wallet')),
          ],
        ),
      );
      if (allowed != true || !current()) return;
      if (!await _checkHandoff(handoff) || !current()) return;
      final uri = Uri(scheme: 'lightning', path: handoff.invoice);
      // A sheet owns at most one dispatch, independent of the launch outcome.
      // Retire its manual QR/copy authority BEFORE calling the platform.
      setState(() {
        _walletLaunchAttempted = true;
        _phase = 'handoff';
        _invoice = '';
        handoff.invalidate();
        _invoiceTimer?.cancel();
        _invoiceTimer = null;
      });
      final opened = await (widget.openWallet?.call(uri) ??
          launchUrl(uri, mode: LaunchMode.externalApplication));
      if (!opened && sameContext() && _foreground && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'No wallet launch confirmed. Check wallet history before starting another request.'),
        ));
      }
    } catch (_) {
      if (sameContext() && _foreground && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_walletLaunchAttempted
              ? 'Wallet launch outcome unknown. Check wallet history; MolStr will not retry.'
              : 'Could not open confirmation. No wallet handoff was attempted.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _handoffBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final handoff = _handoff;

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
                if (_walletLaunchAttempted) ...[
                  const Text(
                      'Wallet handoff already attempted. Payment is not confirmed. '
                      'Check your wallet history before closing this sheet and starting any new request.'),
                  TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close')),
                ],
                if (!_walletLaunchAttempted && _phase == 'connected') ...[
                  const Text(
                      'Connected-wallet flow opened. This external-wallet screen is now closed to further invoice requests. '
                      'If a payment was attempted, check wallet history before doing anything else. Never retry an uncertain payment.'),
                  TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close')),
                ],
                if (!_walletLaunchAttempted && _phase == 'form') ...[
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
                  if (widget.noteEvent?.kind == 1 &&
                      widget.noteEvent?.pubkey == widget.recipientPubkeyHex &&
                      widget.torProxyService != null)
                    TextButton.icon(
                        onPressed: _openConnected,
                        icon: const Icon(Icons.account_balance_wallet_outlined),
                        label:
                            const Text('Use guarded connected wallet instead')),
                ],
                if (!_walletLaunchAttempted && _phase == 'loading') ...[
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
                if (!_walletLaunchAttempted && _phase == 'invoice') ...[
                  Text(
                    'Pay $_sats sats in your wallet',
                    style: tabularStyle(textTheme.titleLarge),
                  ),
                  const SizedBox(height: 12),
                  Text('Provider: ${widget.recipientLud16.split('@').last}',
                      style: textTheme.bodySmall),
                  if (_commitmentKind ==
                      ExternalZapCommitmentKind.providerProxied)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _acceptUnboundInvoice,
                      onChanged: _handoffBusy
                          ? null
                          : (value) => setState(
                              () => _acceptUnboundInvoice = value ?? false),
                      title: const Text(
                          'I understand this invoice does not commit to the signed zap request. I will independently check the recipient in my wallet.'),
                    ),
                  if (_manualInvoiceAllowed)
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
                  if (_manualInvoiceAllowed)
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
                        onPressed: _handoffBusy || !_manualInvoiceAllowed
                            ? null
                            : () => _copyInvoice(handoff),
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('Copy'),
                      ),
                      FilledButton.icon(
                        onPressed: _handoffBusy ||
                                _walletLaunchAttempted ||
                                !_manualInvoiceAllowed
                            ? null
                            : () => _openWallet(handoff),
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
                    'Connected-wallet payments use a separate explicit review flow; '
                    'do not pay this external invoice in both wallets. '
                    'Signature, mainnet, amount and expiry checks do not authenticate '
                    'the human recipient. Only a request-committed invoice binds the '
                    'signed zap request. Check amount and recipient in your wallet. '
                    'Opening or copying an invoice is not proof of payment.',
                    style: textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Automatic zap totals and notifications remain unavailable. '
                    'Use Verify zaps on a note for an optional observed subtotal. '
                    'Check your wallet for payment status.',
                    style: textTheme.bodySmall,
                  ),
                ],
                if (!_walletLaunchAttempted && _phase == 'error') ...[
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
