import 'package:flutter/material.dart';

import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/build_identity_scope.dart';
import 'onboarding_page.dart';

/// First-run introduction (shown once, before the shell).
///
/// Tells new users what MolStr is and how it protects them, then hands off
/// to the identity onboarding (create / import / connect a signer). The
/// one-shot flag lives in SharedPreferences and is set the moment the user
/// continues, so subsequent launches go straight to the app shell.
class GettingStartedPage extends StatelessWidget {
  const GettingStartedPage({super.key, required this.onFinished});

  /// Called when onboarding completes — or when the user skips. Marking
  /// the intro done swaps the root `home:` widget, which is only safe once
  /// no route pushed from this page is mid-transition.
  final VoidCallback onFinished;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final identity = BuildIdentityScope.maybeOf(context);
    final appName = BuildIdentityScope.nameOf(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 24),
                    Text(
                      'Welcome to $appName',
                      style: theme.textTheme.headlineMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    if (identity?.isAndroidDevelopment == true) ...[
                      Text(
                        'Development build — separate local data. Not a public release. '
                        'Your existing MolStr installation is not migrated or replaced.',
                        style: theme.textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                    ],
                    Text(
                      'A lightweight, privacy-focused client for Nostr — the '
                      'decentralized social network. No trackers, no middleman '
                      'servers, no ads.',
                      style: theme.textTheme.bodyLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 32),
                    _Feature(
                      icon: Icons.shield_outlined,
                      color: tokens.statusSecure,
                      title: 'Private by default',
                      text: 'Remote images stay hidden until you tap them, Tor '
                          'routing is one switch away, and relays only learn what '
                          'you actively request.',
                    ),
                    _Feature(
                      icon: Icons.key_outlined,
                      color: tokens.accentPrimary,
                      title: 'Your identity, your keys',
                      text:
                          'Create a local key on this device, sign in with Amber '
                          'on Android, or connect a remote signer (bunker). Your '
                          'key never has to leave your control.',
                    ),
                    _Feature(
                      icon: Icons.hub_outlined,
                      color: tokens.accentPrimary,
                      title: 'You choose the relays',
                      text:
                          'MolStr contacts only the relays you configure. Notes, '
                          'private messages, and games are fetched on demand — '
                          'nothing loads behind your back.',
                    ),
                    _Feature(
                      icon: Icons.sports_esports_outlined,
                      color: tokens.accentPrimary,
                      title: 'Games, zaps and tips',
                      text:
                          'Discover Nostr games through NIP-89 handlers, request '
                          'Lightning zap invoices for your external wallet, or tip '
                          'in Monero. Connected-wallet zaps require explicit review and confirmation. '
                          'Verify zaps offers optional, on-demand receipt checks.',
                    ),
                    const SizedBox(height: 32),
                    FilledButton.icon(
                      onPressed: () async {
                        // Push onboarding FIRST; only mark the intro done when
                        // it completes. Setting the flag before navigating swaps
                        // the root `home:` underneath this live route — the race
                        // that blank-screened the first key import (beta
                        // finding #2).
                        final saved = await Navigator.of(context).push<bool>(
                          MaterialPageRoute<bool>(
                            builder: (_) => const OnboardingPage(),
                          ),
                        );
                        if (saved == true) onFinished();
                      },
                      icon: const Icon(Icons.arrow_forward),
                      label: const Text('Create account or sign in'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: onFinished,
                      child: const Text('Skip for now — explore the app first'),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'MolStr is free and open source (MIT). No account, email, '
                      'or phone number is required.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: tokens.textMuted),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Feature extends StatelessWidget {
  const _Feature({
    required this.icon,
    required this.color,
    required this.title,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.borderSubtle),
              color: tokens.surfaceCard,
            ),
            child: Icon(icon, size: 22, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  text,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: tokens.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
