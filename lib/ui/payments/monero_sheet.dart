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
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MoneroSheet(
      recipientName: recipientName,
      moneroAddress: moneroAddress,
      notePreview: notePreview,
    ),
  );
}

class MoneroSheet extends StatefulWidget {
  const MoneroSheet({
    super.key,
    required this.recipientName,
    required this.moneroAddress,
    this.notePreview,
  });

  final String recipientName;
  final String moneroAddress;
  final String? notePreview;

  @override
  State<MoneroSheet> createState() => _MoneroSheetState();
}

class _MoneroSheetState extends State<MoneroSheet> {
  final _amountController = TextEditingController();
  final _descController = TextEditingController();

  @override
  void dispose() {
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

  Future<void> _openWallet(String uri) async {
    try {
      final ok = await launchUrl(
        Uri.parse(uri),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No Monero wallet found. Copy the address.'),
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
    final amountInput = _amountController.text.trim();
    String? amountError;
    if (amountInput.isNotEmpty) {
      try {
        normalizeXmrAmount(amountInput);
      } on FormatException catch (e) {
        amountError = e.message;
      }
    }

    String uri;
    try {
      uri = buildMoneroUri(
        address: widget.moneroAddress,
        amountXmr: amountInput.isEmpty ? null : amountInput,
        description:
            _descController.text.trim().isEmpty ? null : _descController.text,
      );
    } catch (_) {
      uri = 'monero:${widget.moneroAddress}';
    }
    final uriReady = amountError == null;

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
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Amount (XMR, optional)',
                    hintText: '0.1',
                    errorText: amountError,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _descController,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 8),
                Center(
                  child: LayoutBuilder(
                    builder: (context, constraints) => MolStrQrBox(
                      data: uri,
                      size: math.min(
                          180.0, math.max(120.0, constraints.maxWidth - 24)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  uri,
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
                      onPressed: () => _copy(widget.moneroAddress, 'Address'),
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copy address'),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          uriReady ? () => _copy(uri, 'Payment link') : null,
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('Copy link'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: uriReady ? () => _openWallet(uri) : null,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open in Monero wallet'),
                ),
                const SizedBox(height: 8),
                Text(
                  'Private on-chain. MolStr only builds the link; it does not '
                  'track payment.',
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
