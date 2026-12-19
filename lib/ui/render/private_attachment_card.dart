import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/nostr/encrypted_attachment.dart';
import '../../core/nostr/http_url_policy.dart';

/// No network request or plaintext file is created merely by showing a DM.
class PrivateAttachmentCard extends StatefulWidget {
  const PrivateAttachmentCard(
      {super.key, required this.attachment, required this.isAccountCurrent});
  final EncryptedAttachment attachment;
  final Future<bool> Function() isAccountCurrent;
  @override
  State<PrivateAttachmentCard> createState() => _PrivateAttachmentCardState();
}

class _PrivateAttachmentCardState extends State<PrivateAttachmentCard> {
  bool _busy = false;
  Uint8List? _clear;
  String? _error;

  @override
  void didUpdateWidget(covariant PrivateAttachmentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.attachment, widget.attachment)) {
      _clear = null;
      _error = null;
    }
  }

  Future<void> _download() async {
    if (_busy) return;
    final descriptor = widget.attachment;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await widget.isAccountCurrent() || !mounted) return;
      final response = await fetchBoundedHttpBytes(Uri.parse(descriptor.url),
          maxBytes: EncryptedAttachment.maxPlainBytes + 16,
          timeout: const Duration(seconds: 60));
      if (response.statusCode != 200) {
        throw const FormatException('Download failed.');
      }
      final clear = await descriptor.decrypt(response.bodyBytes);
      if (!mounted ||
          !identical(descriptor, widget.attachment) ||
          !await widget.isAccountCurrent() ||
          !mounted) {
        return;
      }
      setState(() => _clear = clear);
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Could not securely download/decrypt the attachment. Nothing was saved.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final clear = _clear;
    if (clear == null || _busy) return;
    final allow = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('Save decrypted attachment?'),
                content: const Text(
                    'The saved file is no longer encrypted. Other apps or backups may access it. Save only if you trust the sender.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Cancel')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Choose location'))
                ]));
    if (allow != true ||
        !mounted ||
        !await widget.isAccountCurrent() ||
        !mounted) {
      return;
    }
    final extension = switch (widget.attachment.mimeType) {
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      'video/mp4' => 'mp4',
      'video/webm' => 'webm',
      _ => 'mov',
    };
    setState(() => _busy = true);
    try {
      await FilePicker.saveFile(
          fileName: 'molstr-attachment.$extension',
          bytes: clear,
          mimeType: widget.attachment.mimeType);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save the attachment.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = widget.attachment.mimeType.startsWith('image/');
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Encrypted ${image ? 'image' : 'video'} attachment'),
          const Text(
              'Loads only when you choose. The host can observe a download.'),
          if (_error != null) Text(_error!),
          if (_clear != null && image)
            Image(
                image: ResizeImage(MemoryImage(_clear!),
                    width: 1024, height: 1024, policy: ResizeImagePolicy.fit),
                height: 200,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Text(
                    'Image preview unavailable; the verified file can still be saved.')),
          if (_clear == null)
            TextButton.icon(
                onPressed: _busy ? null : _download,
                icon: const Icon(Icons.lock_open),
                label: Text(_busy ? 'Downloading…' : 'Download & decrypt'))
          else
            TextButton.icon(
                onPressed: _busy ? null : _save,
                icon: const Icon(Icons.save_alt),
                label: const Text('Save decrypted file…')),
        ]);
  }
}
