import 'package:flutter/material.dart';

/// The dialog owns its controller through the entire reverse route transition.
/// Awaiting showDialog completes on pop, before its TextField is unmounted.
Future<String?> showEncryptedUploadDialog(BuildContext context) =>
    showDialog<String>(
        context: context, builder: (_) => const _EncryptedUploadDialog());

class _EncryptedUploadDialog extends StatefulWidget {
  const _EncryptedUploadDialog();

  @override
  State<_EncryptedUploadDialog> createState() => _EncryptedUploadDialogState();
}

class _EncryptedUploadDialogState extends State<_EncryptedUploadDialog> {
  static const _defaultServer = 'https://blossom.primal.net';
  final _server = TextEditingController(text: _defaultServer);
  String _selectedServer = _defaultServer;

  @override
  void dispose() {
    _server.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: const Text('Upload encrypted attachment?'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'The file is encrypted on this device before upload. Only encrypted bytes go to the host; its URL and decryption key go inside your encrypted message. The host still sees your upload identity, IP address and file size. It must accept encrypted binary files (application/octet-stream), not just images/videos. Other clients need NIP-17 kind-15 support. Removing the draft does not delete the encrypted upload.'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
                initialValue: _selectedServer,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Upload server'),
                items: const [
                  DropdownMenuItem(
                      value: 'https://nostr.download',
                      child: Text('nostr.download')),
                  DropdownMenuItem(
                      value: _defaultServer,
                      child: Text('blossom.primal.net (current default)')),
                  DropdownMenuItem(
                      value: 'https://cdn.hzrd149.com',
                      child: Text('cdn.hzrd149.com')),
                  DropdownMenuItem(
                      value: 'custom', child: Text('Custom server…')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _selectedServer = value);
                }),
            const SizedBox(height: 8),
            Text(switch (_selectedServer) {
              'https://nostr.download' =>
                'Image/video uploads and decryption were device-tested with this host. Files may expire; keep your own backup.',
              _defaultServer =>
                'This host rejected encrypted binary files with HTTP 415 in device tests.',
              'https://cdn.hzrd149.com' =>
                'This host rejected upload authorization with HTTP 401 in device tests. Upload permission is not guaranteed.',
              _ => 'Use a Blossom host that accepts encrypted binary files.',
            }),
            const Text(
                'Selection applies to this attachment only. There is no automatic fallback.'),
            if (_selectedServer == 'custom') ...[
              const SizedBox(height: 12),
              TextField(
                  controller: _server,
                  onChanged: (_) => setState(() {}),
                  decoration:
                      const InputDecoration(labelText: 'Blossom server')),
            ],
          ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            TextButton(
                onPressed:
                    _selectedServer == 'custom' && _server.text.trim().isEmpty
                        ? null
                        : () => Navigator.pop(
                            context,
                            _selectedServer == 'custom'
                                ? _server.text.trim()
                                : _selectedServer),
                child: const Text('Encrypt & upload'))
          ]);
}
