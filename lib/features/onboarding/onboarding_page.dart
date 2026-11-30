import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/nostr/identity_service.dart';
import 'connect_signer_page.dart';
import 'create_key_page.dart';
import 'import_key_page.dart';

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  bool _connectingAmber = false;

  Future<void> _openCreate(BuildContext context) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const CreateKeyPage(),
      ),
    );

    if (saved == true && context.mounted) {
      Navigator.of(context).pop<bool>(true);
    }
  }

  Future<void> _openImport(BuildContext context) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const ImportKeyPage(),
      ),
    );

    if (saved == true && context.mounted) {
      Navigator.of(context).pop<bool>(true);
    }
  }

  Future<void> _openSigner(BuildContext context) async {
    final connected = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const ConnectSignerPage(),
      ),
    );
    if (connected == true && context.mounted) {
      Navigator.of(context).pop<bool>(true);
    }
  }

  Future<void> _connectAmber(BuildContext context) async {
    setState(() => _connectingAmber = true);
    try {
      await IdentityService().connectAmber();
      if (context.mounted) Navigator.of(context).pop<bool>(true);
    } on PlatformException catch (error) {
      if (!context.mounted) return;
      final message = switch (error.code) {
        'amber_not_found' =>
          'Install Amber or another NIP-55 signer, then try again.',
        'amber_rejected' => 'The sign-in request was rejected in Amber.',
        _ => 'Could not connect to Amber. Try again.',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not connect to Amber. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _connectingAmber = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Get started')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(24),
            shrinkWrap: true,
            children: [
              Icon(
                Icons.key_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                'Your identity belongs to you',
                style: theme.textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              const Text(
                'A Nostr public key identifies your account. Use a local key '
                'or connect a signer. With Amber or a remote signer, your '
                'private key stays outside MolStr.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text(
                        'Before you begin',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'If you create or import a local key, back it up '
                        'safely. Anyone with your private key can act as you. '
                        'Relays you connect to can see your IP address '
                        'and the events you request.',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: () => _openCreate(context),
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Create a new key'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _openImport(context),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Import an existing key'),
              ),
              const SizedBox(height: 8),
              if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                OutlinedButton.icon(
                  onPressed:
                      _connectingAmber ? null : () => _connectAmber(context),
                  icon: const Icon(Icons.phonelink_lock_outlined),
                  label: Text(
                    _connectingAmber
                        ? 'Waiting for Amber…'
                        : 'Sign in with Amber',
                  ),
                ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () => _openSigner(context),
                icon: const Icon(Icons.link),
                label: const Text('Connect a signer'),
              ),
              const SizedBox(height: 16),
              Text(
                'Remote signers work across platforms. Amber is available '
                'only on Android.',
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
