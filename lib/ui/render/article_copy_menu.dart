import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';

/// Copies only public identifiers. Never fetches or opens the copied link.
class ArticleCopyMenu extends StatelessWidget {
  const ArticleCopyMenu({super.key, required this.article});
  final ArticleData article;

  String? get _naddr {
    try {
      return Nip19.naddrFromCoordinate(
          pubkeyHex: article.event.pubkey,
          kind: article.event.kind,
          identifier: article.event.dTag);
    } on FormatException {
      return null; // A d-tag may exceed NIP-19's one-byte TLV length.
    }
  }

  Future<void> _copy(BuildContext context, String action) async {
    final naddr = _naddr;
    if (action == 'naddr' && naddr == null) return;
    final note = Nip19.encodeKey('note', article.event.id);
    final text = switch (action) {
      'naddr' => naddr!,
      'link' => 'https://njump.me/${naddr ?? note}',
      _ => note,
    };
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(action == 'link'
              ? 'Article link copied.'
              : 'Article identifier copied.')));
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not copy the article reference.')));
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
      tooltip: 'Copy article reference',
      icon: const Icon(Icons.copy_outlined),
      onSelected: (action) => _copy(context, action),
      itemBuilder: (_) => [
            PopupMenuItem(
                value: 'naddr',
                enabled: _naddr != null,
                child: const Text('Copy article ID (naddr)')),
            const PopupMenuItem(
                value: 'link', child: Text('Copy article link')),
            const PopupMenuItem(
                value: 'event', child: Text('Copy event ID (note1…)')),
          ]);
}
