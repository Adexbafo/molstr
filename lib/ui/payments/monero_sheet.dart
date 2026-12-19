import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/payments/monero.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_qr_box.dart';

Future<void> showMoneroSheet({
  required BuildContext context,
  required String recipientName,
  required String moneroAddress,
  String? notePreview,
  String? initialDescription,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MoneroSheet(
      recipientName: recipientName,
      moneroAddress: moneroAddress,
      notePreview: notePreview,
      initialDescription: initialDescription,
    ),
  );
}

class MoneroSheet extends StatefulWidget {
  const MoneroSheet({
    super.key,
    required this.recipientName,
    required this.moneroAddress,
    this.notePreview,
    this.initialDescription,
    this.openWallet,
  });

  final String recipientName;
  final String moneroAddress;
  final String? notePreview;
  final String? initialDescription;
  @visibleForTesting
  final Future<bool> Function(Uri uri)? openWallet;

  @override
  State<MoneroSheet> createState() => _MoneroSheetState();
}

class _MoneroSheetState extends State<MoneroSheet> with WidgetsBindingObserver {
  bool _busy = false;
  bool _consumed = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _descController.text = widget.initialDescription ?? '';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      ++_revision;
    }
  }

  @override
  void didUpdateWidget(covariant MoneroSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.moneroAddress != widget.moneroAddress ||
        oldWidget.recipientName != widget.recipientName ||
        oldWidget.initialDescription != widget.initialDescription) {
      ++_revision;
      _consumed = false;
    }
  }

  void _edited(String _) {
    setState(() {
      ++_revision;
      _consumed = false;
    });
  }

  final _amountController = TextEditingController();
  final _descController = TextEditingController();

  @override
  void dispose() {
    ++_revision;
    WidgetsBinding.instance.removeObserver(this);
    _amountController.dispose();
    _descController.dispose();
    super.dispose();
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$label copied.')));
  }

  void _notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _openWallet(String uri) async {
    if (_busy || _consumed) return;
    final revision = _revision;
    setState(() => _busy = true);
    try {
      final parsed = Uri.parse(uri);
      final allowed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: const Text('Open external Monero wallet?'),
                  content: SingleChildScrollView(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        const Text(
                            'Verify the full receiving address, amount and fees in your wallet before paying. Opening a wallet is not proof of payment. The external wallet is outside MolStr’s Tor routing.'),
                        const SizedBox(height: 12),
                        SelectableText(parsed.path),
                        Text(
                            'Amount: ${parsed.queryParameters['tx_amount'] ?? 'Not specified — choose in wallet'} XMR'),
                        if (parsed.queryParameters['tx_description']
                            case final description?)
                          Text('Description: $description'),
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Open wallet'))
                  ]));
      if (allowed != true || !mounted) return;
      if (_revision != revision) {
        _notice('Payment details or app context changed. Review again.');
        return;
      }
      // Consume before platform dispatch; a thrown call may still have opened a wallet.
      setState(() => _consumed = true);
      final opened = await (widget.openWallet?.call(parsed) ??
          launchUrl(parsed, mode: LaunchMode.externalApplication));
      _notice(opened
          ? 'External wallet opened. Payment is not confirmed.'
          : 'No wallet launch was confirmed. Check your wallet before trying again.');
    } catch (_) {
      _notice(
          'Wallet launch outcome unknown. Check your wallet; MolStr will not retry.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final amountInput = _amountController.text.trim();
    String? amountError;
    if (amountInput.isNotEmpty) {
      try {
        normalizeXmrAmount(amountInput);
      } on FormatException catch (e) {
        amountError = e.message;
      }
    }

    String? uri;
    String? uriError;
    try {
      uri = buildMoneroUri(
        address: widget.moneroAddress,
        amountXmr: amountInput.isEmpty ? null : amountInput,
        description:
            _descController.text.trim().isEmpty ? null : _descController.text,
      );
    } on FormatException catch (error) {
      uriError = error.message.toString();
    }
    final uriReady = uri != null && amountError == null;
    final paymentUri = uri;

    return SafeArea(
      top: false,
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ResponsiveCenter(
            maxWidth: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Tip ${widget.recipientName} in Monero',
                    style: textTheme.headlineSmall),
                const SizedBox(height: 8),
                SelectableText(
                  widget.moneroAddress,
                  style: tokens.mono.copyWith(
                    fontSize: 11.5,
                    color: tokens.textMuted,
                  ),
                ),
                if (widget.notePreview != null) ...[
                  const SizedBox(height: 8),
                  Text(widget.notePreview!, style: textTheme.bodySmall),
                ],
                const SizedBox(height: 16),
                TextField(
                  controller: _amountController,
                  enabled: !_busy,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Amount (XMR, optional)',
                    hintText: '0.1',
                    errorText: amountError,
                  ),
                  onChanged: _edited,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _descController,
                  enabled: !_busy,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                  ),
                  onChanged: _edited,
                ),
                const SizedBox(height: 8),
                if (paymentUri != null)
                  Center(
                    child: LayoutBuilder(
                      builder: (context, constraints) => MolStrQrBox(
                        data: paymentUri,
                        size: math.min(
                            180.0, math.max(120.0, constraints.maxWidth - 24)),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                if (paymentUri != null)
                  SelectableText(
                    paymentUri,
                    style: tokens.mono.copyWith(
                      fontSize: 11.5,
                      color: tokens.textMuted,
                    ),
                  ),
                if (uriError != null)
                  Text('Payment link unavailable: $uriError'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: !_busy &&
                              isValidMoneroAddress(widget.moneroAddress)
                          ? () => _copy(widget.moneroAddress.trim(), 'Address')
                          : null,
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copy address'),
                    ),
                    OutlinedButton.icon(
                      onPressed: uriReady && !_busy
                          ? () => _copy(paymentUri!, 'Payment link')
                          : null,
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('Copy link'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: uriReady && !_busy && !_consumed
                      ? () => _openWallet(paymentUri!)
                      : null,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open in Monero wallet'),
                ),
                const SizedBox(height: 8),
                Text(
                  'Only mainnet addresses with valid encoding/checksum are accepted; '
                  'this does not prove ownership. Your external wallet checks fees and sends payment.',
                  style: textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
