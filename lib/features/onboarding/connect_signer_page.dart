import 'package:flutter/material.dart';

import '../../core/nostr/identity_service.dart';
import '../../ui/theme/app_design_tokens.dart';

class ConnectSignerPage extends StatefulWidget {
  const ConnectSignerPage({super.key});

  @override
  State<ConnectSignerPage> createState() => _ConnectSignerPageState();
}

class _ConnectSignerPageState extends State<ConnectSignerPage> {
  final _identityService = IdentityService();
  final _controller = TextEditingController();
  bool _obscure = true;
  bool _connecting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _connecting = true;
      _error = null;
    });

    try {
      await _identityService.connectBunker(_controller.text);
      if (mounted) Navigator.of(context).pop<bool>(true);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not connect to the remote signer. Check the URL, '
              'relay connection, and signer approval.';
        });
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect a signer')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: MolStrWidths.formMax),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
            shrinkWrap: true,
            children: [
              Text(
                'Connect a NIP-46 signer',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              const Text(
                'Paste the bunker:// connection URL from your signer. It '
                'contains a secret permission to request signatures, so MolStr '
                'stores it only in device secure storage. Your private key '
                'stays with the signer.',
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _controller,
                obscureText: _obscure,
                autocorrect: false,
                enableSuggestions: false,
                minLines: 1,
                maxLines: _obscure ? 1 : 5,
                decoration: InputDecoration(
                  labelText: 'Bunker connection URL',
                  errorText: _error,
                  suffixIcon: IconButton(
                    tooltip: _obscure
                        ? 'Show connection URL'
                        : 'Hide connection URL',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _connecting ? null : _connect,
                icon: _connecting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.link),
                label: Text(_connecting ? 'Waiting for signer…' : 'Connect'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
