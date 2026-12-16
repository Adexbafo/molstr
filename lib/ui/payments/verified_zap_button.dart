import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/payments/zap_receipt_session.dart';

/// Optional verification is explicit per note; merely scrolling a feed or
/// opening this sheet does not disclose authors' addresses to providers.
class VerifiedZapButton extends StatefulWidget {
  const VerifiedZapButton({super.key, required this.target});
  final NostrEvent target;

  @override
  State<VerifiedZapButton> createState() => _VerifiedZapButtonState();
}

class _VerifiedZapButtonState extends State<VerifiedZapButton>
    with WidgetsBindingObserver {
  ZapReceiptSession? _session;
  ModalRoute<void>? _sheetRoute;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _session?.cancelCurrent();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configure();
  }

  @override
  void didUpdateWidget(covariant VerifiedZapButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.target.id != widget.target.id) _configure(force: true);
  }

  void _dismissSheet() {
    final route = _sheetRoute;
    _sheetRoute = null;
    if (route == null) return;
    // Widget replacement/disposal may run during build. Remove only this
    // sheet after the frame, never pop a different route above it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _configure({bool force = false}) {
    final route = InteractionsScope.of(context)?.torProxyService;
    if (!force && identical(_session?.routing, route)) return;
    _dismissSheet();
    _session?.dispose();
    _session = route == null
        ? null
        : ZapReceiptSession(target: widget.target, routing: route);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dismissSheet();
    _session?.dispose();
    super.dispose();
  }

  String _sats(int msats) {
    final whole = msats ~/ 1000;
    final fraction = msats % 1000;
    return fraction == 0
        ? '$whole'
        : '$whole.${fraction.toString().padLeft(3, '0')}';
  }

  Future<void> _open() async {
    final session = _session;
    final interactions = InteractionsScope.of(context);
    if (session == null || interactions == null || _sheetRoute != null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => AnimatedBuilder(
        animation: session,
        builder: (context, _) {
          _sheetRoute = ModalRoute.of<void>(context);
          if (!mounted || !identical(session, _session)) {
            return const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Receipt context changed. Close and check again.'));
          }
          final result = session.aggregate;
          final msats = result?.msatsByTarget[session.target.id];
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Verify observed zaps',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  const Text(
                      'This optional check queries your configured relays and contacts the note author’s Lightning provider using their newest signed profile observed on those relays. The provider sees the requested address and time, and your IP unless Tor is enabled. No receipt-supplied URL is followed. Tor failure never falls back to a direct provider connection.'),
                  const SizedBox(height: 12),
                  const Text(
                      'A matching BOLT11 invoice and provider signature authenticate a provider assertion, not the human recipient or independent settlement. Relays can omit data. Only this bounded snapshot is counted; refreshed snapshots replace, never add to, the previous subtotal. Evidence expires after at most two minutes or on routing change. No payment is initiated.'),
                  const SizedBox(height: 12),
                  if (session.busy) const LinearProgressIndicator(),
                  if (msats != null)
                    Text(
                        'Observed, authenticated subtotal: ${_sats(msats)} sats'),
                  if (result != null)
                    Text(
                        '${result.entries.length} accepted receipt(s); ${result.ignoredDuplicates} duplicate(s) ignored; ${result.conflictedPayments} conflicted payment(s) excluded; ${result.unverifiedInputs} unverified input(s).'),
                  if (session.message != null)
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(session.message!)),
                  FilledButton.icon(
                    onPressed: session.busy
                        ? null
                        : () => session.verify(List.of(interactions.relays)),
                    icon: const Icon(Icons.verified_outlined),
                    label: Text(
                        session.busy ? 'Verifying…' : 'Check receipts now'),
                  ),
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close')),
                ]),
          );
        },
      ),
    );
    _sheetRoute = null;
    if (session.busy) session.cancelCurrent();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (session == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        final msats = session.aggregate?.msatsByTarget[widget.target.id];
        final label = msats == null
            ? 'Verify zaps'
            : 'Verify zaps — ${_sats(msats)} sats observed';
        return Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Semantics(
            label: label,
            child: IconButton(
              onPressed: _open,
              icon: Icon(
                  msats == null ? Icons.verified_outlined : Icons.verified,
                  size: 19),
            ),
          ),
        );
      },
    );
  }
}
