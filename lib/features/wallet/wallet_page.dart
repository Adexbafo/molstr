import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../../core/network/tor_proxy_service.dart';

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
    this.getBalance,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  @visibleForTesting
  final Future<NwcInfoProbeResult> Function(NwcConnection)? infoProbe;
  @visibleForTesting
  final Future<NwcResponse?> Function(NwcConnection, NwcEncryption)? getInfo;
  @visibleForTesting
  final Future<NwcResponse?> Function(NwcConnection, NwcEncryption)? getBalance;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

String _relayEndpointLabel(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) {
    return 'Configured relay (details hidden)';
  }
  // Relay paths and queries may themselves contain bearer credentials.
  return Uri(
          scheme: uri.scheme,
          host: uri.host,
          port: uri.hasPort ? uri.port : null)
      .toString();
}

const _displayableMethods = {
  'get_info',
  'get_balance',
  'pay_invoice',
  'make_invoice',
  'lookup_invoice',
  'list_transactions',
  'pay_keysend',
  'multi_pay_invoice',
  'multi_pay_keysend',
  'get_budget',
  'get_permissions',
  'sign_message',
};

class _WalletPageState extends State<WalletPage> with WidgetsBindingObserver {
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
  VoidCallback? _stopRead;
  DateTime? _statusAt;

  bool _foreground = true;
  bool _retired = false;
  final _revision = ValueNotifier<int>(0);
  int _operation = 0;
  late List<String> _boundRelays;
  _WalletReview? _view;
  Identity? _owner;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _boundRelays = List<String>.unmodifiable(widget.relays);
    _restore();
  }

  @override
  void didUpdateWidget(covariant WalletPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.identityService, widget.identityService) ||
        !identical(oldWidget.relayService, widget.relayService) ||
        !listEquals(_boundRelays, widget.relays)) {
      _retire(deferNotification: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && (_busy || _uriController.text.isNotEmpty)) _retire();
  }

  void _retire({bool deferNotification = false}) {
    if (!mounted || _retired) return;
    _retired = true;
    _stopRead?.call();
    // Retirement is synchronous. Only overlay notification is deferred when
    // the parent is rebuilding; marking a sibling dialog dirty during that
    // build would violate Flutter's build-phase invariant.
    if (deferNotification) {
      final retiredRevision = _revision.value;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _retired && _revision.value == retiredRevision) {
          _revision.value++;
        }
      });
    } else {
      _revision.value++;
    }
    _uriController.clear();
    setState(() {
      _loading = false;
      _busy = false;
      _connection = null;
      _view = null;
      _owner = null;
      _info = null;
      _balanceText = null;
      _statusAt = null;
      _canPay = false;
      _error =
          'Wallet context changed or review expired. Cancel any dialog, then reload wallet context and review again. '
          'A storage operation already started may have completed; check the original account. '
          'Disconnecting does not revoke a credential or cancel a payment.';
    });
  }

  void _expire(_WalletReview review) {
    if (mounted && review.revision == _revision.value) _retire();
  }

  Future<void> _reloadWalletContext() async {
    if (!_retired || !_foreground) return;
    if (_store.isMutatingCredentials ||
        widget.identityService.isMutatingCredentials) {
      _message(
          'Wallet storage or account change is still in progress. Wait before reloading.');
      return;
    }
    _revision.value++;
    _boundRelays = List<String>.unmodifiable(widget.relays);
    setState(() {
      _retired = false;
      _loading = true;
      _error = null;
    });
    await _restore();
  }

  bool _current(_WalletReview review,
          {bool checkWallet = true,
          bool checkAge = true,
          bool checkIdentity = true}) =>
      mounted &&
      !_retired &&
      _foreground &&
      review.revision == _revision.value &&
      identical(review.identity, widget.identityService) &&
      identical(review.relay, widget.relayService) &&
      listEquals(review.relays, widget.relays) &&
      (!checkIdentity ||
          (!review.identity.isMutatingCredentials &&
              review.identity.mutationGeneration ==
                  review.identityGeneration)) &&
      identical(review.routing, TorProxyService.activeInstalledService) &&
      review.routing?.routingGeneration == review.routingGeneration &&
      (!checkWallet ||
          (!_store.isMutatingCredentials &&
              _store.mutationGeneration == review.walletGeneration)) &&
      (!checkAge || review.age.elapsed < const Duration(minutes: 2));

  void _require(_WalletReview review) {
    if (!_current(review)) throw const _WalletReviewExpired();
  }

  _WalletReview? _begin(
      {bool requireView = false, bool localInitialization = false}) {
    if (!mounted || _busy || _retired) return null;
    final review = _WalletReview(
        widget, _store.mutationGeneration, _revision.value, ++_operation);
    if (!_current(review, checkIdentity: !localInitialization) ||
        (requireView &&
            (_view == null || !_current(_view!, checkAge: false)))) {
      _retire();
      return null;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    return review;
  }

  bool _sameOwner(Identity? a, Identity? b) =>
      a?.pubkey == b?.pubkey && a?.type == b?.type;

  Future<Identity?> _readIdentity(_WalletReview review,
      {Identity? expected, bool compare = false}) async {
    _require(review);
    final me = await review.identity.currentIdentity();
    _require(review);
    if (compare && !_sameOwner(me, expected)) {
      throw const _WalletReviewExpired();
    }
    return me;
  }

  void _acceptMutation(_WalletReview review, bool committed) {
    if (!committed ||
        !_current(review, checkWallet: false) ||
        _store.isMutatingCredentials ||
        _store.mutationGeneration != review.walletGeneration + 2) {
      throw const _WalletReviewExpired();
    }
    review.walletGeneration += 2;
    _view = review;
  }

  void _finish(_WalletReview review) {
    if (mounted && !_retired && review.operation == _operation) {
      setState(() {
        _busy = false;
        _loading = false;
      });
    }
  }

  void _failure(_WalletReview review, String message) {
    if (!mounted || review.revision != _revision.value) return;
    if (!_current(review)) {
      _expire(review);
      return;
    }
    setState(() => _error = message);
  }

  Future<bool> _confirm(_WalletReview review,
      {required String title,
      required String content,
      required String approve}) async {
    _require(review);
    final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => ValueListenableBuilder<int>(
              valueListenable: _revision,
              builder: (ctx, revision, child) {
                final valid = _current(review);
                return AlertDialog(
                  title: Text(title),
                  content: Text(
                      '${valid ? '' : 'This review expired. Cancel and reload wallet context.\n\n'}$content'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: !valid
                            ? null
                            : () {
                                if (_current(review)) {
                                  Navigator.pop(ctx, true);
                                } else {
                                  _expire(review);
                                }
                              },
                        child: Text(approve)),
                  ],
                );
              },
            ));
    _require(review);
    return result == true;
  }

  @override
  void dispose() {
    _stopRead?.call();
    WidgetsBinding.instance.removeObserver(this);
    _revision.dispose();
    _uriController.dispose();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // Cancellation only stops read-only networking/waiting. It does not revoke
  // a credential, clear a permanent attempt or cancel a wallet-side payment.
  Future<T> _read<T>(_WalletReview review,
      Future<T> Function(NwcPublicationControl) operation) async {
    _require(review);
    final control = NwcPublicationControl();
    final route = review.routing;
    var stopped = false;
    void routeChanged() {
      if (!_current(review)) _expire(review);
    }

    void stop() {
      if (stopped) return;
      stopped = true;
      route?.removeRoutingListener(routeChanged);
      control.cancel();
      if (_stopRead == stop) _stopRead = null;
    }

    _stopRead = stop;
    route?.addRoutingListener(routeChanged);
    try {
      return await operation(control);
    } finally {
      stop();
    }
  }

  // Mounting (including a hidden IndexedStack child) and explicit context
  // reload restore configuration only. They never authorize wallet traffic.
  Future<void> _restore() async {
    final pending = _begin(localInitialization: true);
    if (pending == null) return;
    var review = pending;
    try {
      // No configuration has been displayed and no wallet action is approved.
      // Finish only the recognized local initialization, then mint a NEW view.
      // Existing status/connect/disconnect reviews never use this path.
      final loaded = await pending.identity.readLocalIdentityForLoad(
        isContextCurrent: () => _current(pending, checkIdentity: false),
      );
      if (!_current(pending, checkIdentity: false) ||
          pending.identity.mutationGeneration != loaded.generation) {
        throw const _WalletReviewExpired();
      }
      review = _WalletReview(widget, pending.walletGeneration, pending.revision,
          pending.operation);
      _require(review);
      final me = loaded.identity;
      final connection = me == null ? null : await _store.load(me.pubkey);
      _require(review);
      final encryption = me == null
          ? NwcEncryption.nip44V2
          : await _store.loadEncryption(me.pubkey);
      await _readIdentity(review, expected: me, compare: true);
      _view = review;
      _owner = me;
      setState(() {
        _connection = connection;
        _encryption = encryption;
      });
    } on _WalletReviewExpired {
      _expire(review);
    } catch (_) {
      _failure(review,
          'Could not safely load wallet configuration. Reopen Wallet to review it.');
    } finally {
      _finish(review);
    }
  }

  Future<void> _connect() async {
    final review = _begin(requireView: true);
    if (review == null) return;
    final uri = _uriController.text.trim();
    final infoProbe = widget.infoProbe;
    try {
      if (uri.isEmpty) {
        _failure(review, 'Paste a nostr+walletconnect:// connection string.');
        return;
      }
      final me = await _readIdentity(review, expected: _owner, compare: true);
      if (me == null) {
        _failure(review, 'Connect a key in Profile to use the wallet.');
        return;
      }
      final NwcConnection connection;
      try {
        connection = NwcConnection.parse(uri);
      } on FormatException catch (error) {
        _failure(review, error.message);
        return;
      }
      final probe = await _read(
          review,
          (control) =>
              infoProbe?.call(connection) ??
              probeWalletInfo(
                  connection: connection, publicationControl: control));
      _require(review);
      if (probe.info == null) {
        final reason = switch (probe.status) {
          NwcInfoProbeStatus.cancelled =>
            'The wallet information request was cancelled.',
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
        if (!await _confirm(review,
            title: 'Wallet not verified',
            approve: 'Save unverified',
            content:
                '$reason\n\nYou can save this configuration unverified and try a read-only wallet check. Saving does not confirm a working connection or send a payment.')) {
          _failure(review, 'Wallet configuration was not saved.');
          return;
        }
      }
      await _readIdentity(review, expected: me, compare: true);
      final committed = await _store.saveReviewed(
          me.pubkey, uri, NwcEncryption.nip44V2,
          expectedGeneration: review.walletGeneration,
          isContextCurrent: () => _current(review, checkWallet: false));
      _acceptMutation(review, committed);
      _uriController.clear();
      setState(() {
        _connection = connection;
        _encryption = NwcEncryption.nip44V2;
        _info =
            'Service information observed. Wallet status is not yet confirmed.';
        _balanceText = null;
        _canPay = false;
        _statusAt = null;
      });
      _message(
          'Wallet configuration saved. Use Check wallet status for an explicit read.');
    } on _WalletReviewExpired {
      _expire(review);
    } catch (_) {
      _failure(review,
          'Could not save or check the wallet configuration. Storage may be partially changed; check the original account.');
    } finally {
      _finish(review);
    }
  }

  Future<void> _checkStatus(_WalletReview expectedView) async {
    // Capture the rendered configuration view, not merely this State object.
    // A queued button callback cannot become fresh consent after a reload.
    if (!identical(expectedView, _view)) return;
    if (!_current(expectedView, checkAge: false)) {
      _expire(expectedView);
      return;
    }
    final connection = _connection;
    if (connection == null) return;
    final review = _begin(requireView: true);
    if (review == null) return;
    final getInfo = widget.getInfo;
    final getBalance = widget.getBalance;
    try {
      final me = await _readIdentity(review, expected: _owner, compare: true);
      if (me == null) throw const _WalletReviewExpired();
      final modes = <NwcEncryption>[
        _encryption,
        _encryption == NwcEncryption.nip44V2
            ? NwcEncryption.nip04
            : NwcEncryption.nip44V2
      ];
      NwcRequestUnavailable? transportProblem;
      var requestSent = false;
      for (final mode in modes) {
        _require(review);
        await _verifyConnection(review, me.pubkey, connection);
        NwcResponse? response;
        try {
          response = await _read(
              review,
              (control) =>
                  getInfo?.call(connection, mode) ??
                  walletGetInfo(
                      connection: connection,
                      relayService: review.relay,
                      encryption: mode,
                      publicationControl: control));
          requestSent = true;
        } on NwcRequestUnavailable catch (error) {
          transportProblem = error;
        } catch (_) {/* Never display raw exceptions containing credentials. */}
        _require(review);
        if (response == null) continue;
        await _readIdentity(review, expected: me, compare: true);
        await _verifyConnection(review, me.pubkey, connection);
        final committed = await _store.saveEncryptionReviewed(me.pubkey, mode,
            expectedGeneration: review.walletGeneration,
            isContextCurrent: () => _current(review, checkWallet: false));
        _acceptMutation(review, committed);
        _encryption = mode;
        if (!response.success) {
          setState(() {
            _canPay = false;
            _statusAt = null;
            _balanceText = null;
            _error =
                'Wallet refused get_info. Payment authorization is not confirmed. Check permissions in the wallet itself; remote error details are not displayed.';
          });
          return;
        }
        final methods = (response.result['methods'] as List?)
                ?.whereType<String>()
                .where(_displayableMethods.contains)
                .toSet()
                .toList() ??
            const <String>[];
        String? balanceText;
        if (methods.contains('get_balance')) {
          try {
            _require(review);
            await _verifyConnection(review, me.pubkey, connection);
            final balanceResponse = await _read(
                review,
                (control) =>
                    getBalance?.call(connection, mode) ??
                    walletGetBalance(
                        connection: connection,
                        relayService: review.relay,
                        encryption: mode,
                        publicationControl: control));
            _require(review);
            if (balanceResponse != null && balanceResponse.success) {
              final raw = balanceResponse.result['balance'];
              final msats = raw is num ? raw.toInt() : int.tryParse('$raw');
              if (msats != null) {
                balanceText = msats % 1000 == 0
                    ? '${msats ~/ 1000} sats'
                    : '${(msats / 1000).toStringAsFixed(3)} sats';
              }
            }
          } on _WalletReviewExpired {
            rethrow;
          } catch (_) {
            balanceText = null;
          }
        }
        _require(review);
        setState(() {
          _canPay = methods.contains('pay_invoice');
          _info = methods.isEmpty ? '—' : 'Methods: ${methods.join(', ')}';
          _balanceText = balanceText;
          _statusAt = DateTime.now();
        });
        return;
      }
      _require(review);
      setState(() {
        _canPay = false;
        _statusAt = null;
        _balanceText = null;
        _error = requestSent
            ? 'No valid wallet response was received. Wallet status is unconfirmed.'
            : transportProblem?.toString() ??
                'Could not confirm wallet status. Check the wallet relay and try again.';
      });
    } on _WalletReviewExpired {
      _expire(review);
    } catch (_) {
      _failure(review,
          'Could not safely check wallet status. Reopen Wallet to review it.');
    } finally {
      _finish(review);
    }
  }

  Future<void> _verifyConnection(
      _WalletReview review, String owner, NwcConnection expected) async {
    final stored = await _store.load(owner);
    _require(review);
    if (stored == null ||
        stored.walletPubkey != expected.walletPubkey ||
        stored.secret != expected.secret ||
        !listEquals(stored.relays, expected.relays)) {
      throw const _WalletReviewExpired();
    }
  }

  Future<void> _disconnect() async {
    final connection = _connection;
    if (connection == null) return;
    final review = _begin(requireView: true);
    if (review == null) return;
    try {
      final me = await _readIdentity(review, expected: _owner, compare: true);
      if (me == null) throw const _WalletReviewExpired();
      await _verifyConnection(review, me.pubkey, connection);
      if (!await _confirm(review,
          title: 'Disconnect wallet?',
          approve: 'Disconnect',
          content:
              'Account: ${me.pubkey}\nWallet service: ${connection.walletPubkey}\n\n'
              'MolStr will delete this account’s connection secret from this device. '
              'Revoke it in your wallet too if you no longer trust this device. '
              'This does not revoke the credential at the wallet or cancel a payment.')) {
        return;
      }
      await _readIdentity(review, expected: me, compare: true);
      await _verifyConnection(review, me.pubkey, connection);
      final committed = await _store.clearReviewed(me.pubkey,
          expectedGeneration: review.walletGeneration,
          isContextCurrent: () => _current(review, checkWallet: false));
      _acceptMutation(review, committed);
      setState(() {
        _connection = null;
        _info = null;
        _error = null;
        _balanceText = null;
        _canPay = false;
        _statusAt = null;
      });
    } on _WalletReviewExpired {
      _expire(review);
    } catch (_) {
      _failure(review,
          'Could not disconnect the reviewed wallet. Storage may be partially changed; check the original account.');
    } finally {
      _finish(review);
    }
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
    if (_retired) {
      return ListView(padding: const EdgeInsets.all(20), children: [
        _recoveryButton(context),
        Text(_error ?? 'Wallet review expired.'),
        const SizedBox(height: 16),
        FilledButton.icon(
            onPressed: _reloadWalletContext,
            icon: const Icon(Icons.refresh),
            label: const Text('Reload wallet context')),
      ]);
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
                  enabled: !_busy && !_retired,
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
                  onPressed: _busy || _retired ? null : _connect,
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
    final statusView = _view;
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
                      Text('Relay endpoint (path/query hidden)',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      for (final relay in connection.relays)
                        Text(
                          _relayEndpointLabel(relay),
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
                      Text('Advertised invoice-payment support',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      Text(
                          _canPay
                              ? 'Advertised — not payment authorization'
                              : 'Not confirmed yet',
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
                Text(
                    'Last wallet response: ${_statusAt!.toLocal()}. Not live monitoring.',
                    style: theme.textTheme.bodySmall),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy || _retired || statusView == null
                    ? null
                    : () => _checkStatus(statusView),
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
                onPressed: _busy || _retired ? null : _disconnect,
                icon: const Icon(Icons.link_off),
                label: const Text('Disconnect'),
              ),
              const SizedBox(height: 12),
              Text(
                'Guarded connected-wallet zaps require explicit per-payment review, '
                'confirmation and a permanent attempt journal. Wallet status uses '
                'explicit status and balance checks only. Opening this page or reloading '
                'its context does not check the wallet. Check wallet status contacts '
                'the wallet service, may try both supported encryption modes and saves '
                'the responding mode. It does not send a payment. '
                'For external-wallet zaps, verify the amount '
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

class _WalletReview {
  _WalletReview(
      WalletPage widget, this.walletGeneration, this.revision, this.operation)
      : identity = widget.identityService,
        relay = widget.relayService,
        relays = List<String>.unmodifiable(widget.relays),
        identityGeneration = widget.identityService.mutationGeneration,
        routing = TorProxyService.activeInstalledService,
        routingGeneration =
            TorProxyService.activeInstalledService?.routingGeneration;
  final IdentityService identity;
  final RelayService relay;
  final List<String> relays;
  final int identityGeneration;
  int walletGeneration;
  final int revision;
  final int operation;
  final TorProxyService? routing;
  final int? routingGeneration;
  final Stopwatch age = Stopwatch()..start();
}

class _WalletReviewExpired implements Exception {
  const _WalletReviewExpired();
}
