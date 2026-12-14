import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/molstr_qr_box.dart';

const molstrLightning = 'molstrspt@rizful.com';
const molstrMonero =
    '47MejNNfkM939AbAsaNMWX3Scf87G5LzLPoFfaDsV8oiLhyj3CrMxGDebVKN6JLz38aJJjucDr9fBUZAMtVknmGPGUZM6LX';
const molstrGithub = 'https://github.com/Adexbafo/molstr';

class SupportMolStrPage extends StatelessWidget {
  const SupportMolStrPage({super.key});

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Copied to clipboard')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return Scaffold(
      appBar: AppBar(title: const Text('Support MolStr')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          ResponsiveCenter(
            maxWidth: MolStrWidths.formMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'MolStr is free and open source. Donations support project '
                  'development. MolStr adds no donation fee; wallet, provider, '
                  'or network fees may apply.',
                  style:
                      textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
                ),
                const SizedBox(height: 20),

                // Bitcoin Lightning Section
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.bolt,
                                size: 20, color: tokens.statusWarning),
                            const SizedBox(width: 8),
                            Text('Bitcoin Lightning',
                                style: textTheme.titleMedium),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Center(
                          child: LayoutBuilder(
                            builder: (context, constraints) => MolStrQrBox(
                              data: molstrLightning,
                              size: math.min(
                                160.0,
                                math.max(120.0, constraints.maxWidth - 24),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Center(
                          child: SelectableText(
                            molstrLightning,
                            style: tokens.mono.copyWith(
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Center(
                          child: TextButton.icon(
                            onPressed: () => _copy(context, molstrLightning),
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('Copy Lightning Address'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Monero Section
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.lock_outline,
                                size: 20, color: tokens.accentPrimary),
                            const SizedBox(width: 8),
                            Text('Monero (XMR)', style: textTheme.titleMedium),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Center(
                          child: LayoutBuilder(
                            builder: (context, constraints) => MolStrQrBox(
                              data: 'monero:$molstrMonero',
                              size: math.min(
                                160.0,
                                math.max(120.0, constraints.maxWidth - 24),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        SelectableText(
                          molstrMonero,
                          textAlign: TextAlign.center,
                          style: tokens.mono.copyWith(
                            fontSize: 11.5,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => _copy(context, molstrMonero),
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Copy'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => launchUrl(
                                Uri.parse(
                                    'monero:$molstrMonero?tx_description=MolStr%20Donation'),
                                mode: LaunchMode.externalApplication,
                              ),
                              icon: const Icon(Icons.open_in_new, size: 18),
                              label: const Text('Open Wallet'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // GitHub Link
                Center(
                  child: TextButton.icon(
                    onPressed: () => launchUrl(
                      Uri.parse(molstrGithub),
                      mode: LaunchMode.externalApplication,
                    ),
                    icon: Icon(Icons.star, color: tokens.statusWarning),
                    label: const Text('Star MolStr on GitHub'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
