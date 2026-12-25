import 'package:flutter/material.dart';

import '../../core/nostr/interactions.dart';
import '../../core/nostr/engagement_observations.dart';
import '../../core/network/tor_proxy_service.dart';
import 'zap_request_avatars.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/payments/zap_receipt_session.dart';

/// Optional verification is explicit per note; merely scrolling a feed or
/// opening this sheet does not disclose authors' addresses to providers.
class VerifiedZapButton extends StatefulWidget {
  const VerifiedZapButton(
      {super.key,
      required this.target,
      @visibleForTesting this.sessionFactory});
  @visibleForTesting
  final ZapReceiptSession Function(NostrEvent target, TorProxyService routing,
      bool Function() isContextCurrent)? sessionFactory;
  final NostrEvent target;

  @override
  State<VerifiedZapButton> createState() => _VerifiedZapButtonState();
}

class _VerifiedZapButtonState extends State<VerifiedZapButton>
    with WidgetsBindingObserver {
  ZapReceiptSession? _session;
  ModalRoute<void>? _sheetRoute;
  EngagementScope? _scope;
  Interactions? _interactions;
  bool _foreground = true;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _session?.cancelCurrent();
      _dismissSheet();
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
    final interactions = InteractionsScope.of(context);
    final route = interactions?.torProxyService;
    final scope = interactions?.engagementScope;
    _interactions = interactions;
    if (!force && _scope == scope && identical(_session?.routing, route)) {
      return;
    }
    _dismissSheet();
    _session?.dispose();
    _scope = scope;
    bool current() =>
        mounted &&
        _foreground &&
        _scope == scope &&
        _interactions?.isEngagementScopeCurrent(scope) == true;
    _session = route == null || scope == null
        ? null
        : widget.sessionFactory?.call(widget.target, route, current) ??
            ZapReceiptSession(
                target: widget.target,
                routing: route,
                isContextCurrent: current);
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
    if (session == null ||
        interactions == null ||
        _opening ||
        _sheetRoute != null ||
        !_foreground ||
        !interactions.isEngagementScopeCurrent(_scope)) {
      return;
    }
    _opening = true;
    ModalRoute<void>? openedRoute;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => AnimatedBuilder(
          animation: session,
          builder: (context, _) {
            final sheetRoute = ModalRoute.of<void>(context);
            openedRoute = sheetRoute;
            if (!mounted || !identical(session, _session)) {
              return const Padding(
                  padding: EdgeInsets.all(24),
                  child:
                      Text('Receipt context changed. Close and check again.'));
            }
            _sheetRoute = sheetRoute;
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
                        'A matching BOLT11 invoice and provider signature authenticate a provider assertion, not the human recipient or independent settlement. Relays can omit data. Only this bounded snapshot is counted; refreshed snapshots replace, never add to, the previous subtotal. Evidence expires after at most two minutes or when account, configured relays, routing or app focus changes. The avatar stack uses public request-key placeholders, not fetched profile pictures; anonymous requests do not identify a human sender. No payment is initiated.'),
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
                          : () {
                              // A queued callback from a closed/replaced sheet
                              // is not fresh consent, even in the same account.
                              if (!mounted ||
                                  !_foreground ||
                                  !_opening ||
                                  !identical(session, _session) ||
                                  !identical(sheetRoute, _sheetRoute) ||
                                  sheetRoute?.isCurrent != true ||
                                  !interactions
                                      .isEngagementScopeCurrent(_scope)) {
                                return;
                              }
                              session.verify(List.of(interactions.relays));
                            },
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
    } finally {
      _opening = false;
    }
    // An older modal completion must not clear a newer session's route.
    if (identical(openedRoute, _sheetRoute)) _sheetRoute = null;
    if (session.busy) session.cancelCurrent();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (session == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        final aggregate = session.aggregate;
        final msats = aggregate?.msatsByTarget[widget.target.id];
        // Only authenticated, conflict-excluded candidates enter this stack.
        // Keys may be ephemeral/anonymous: never claim unique human donors.
        final senders = aggregate?.entries
                .where((entry) => entry.targetId == widget.target.id)
                .map((entry) => entry.senderPubkey)
                .toSet()
                .toList() ??
            <String>[];
        senders.sort();
        final label = msats == null
            ? 'Verify zaps'
            : 'Verify zaps — ${_sats(msats)} sats observed. '
                '${senders.length} public request key(s); not verified people. '
                'No profile pictures fetched.';
        return Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Semantics(
            label: label,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                onPressed: _open,
                icon: Icon(
                    msats == null ? Icons.verified_outlined : Icons.verified,
                    size: 19),
              ),
              if (msats != null && senders.isNotEmpty)
                ExcludeSemantics(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                  ZapRequestAvatars(senders: senders),
                  const SizedBox(width: 6),
                  Text('${_sats(msats)} sats observed'),
                  const SizedBox(width: 8),
                ])),
            ]),
          ),
        );
      },
    );
  }
}
