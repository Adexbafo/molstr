import 'package:flutter/material.dart';

import '../../core/nostr/nostr_event.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/molstr_avatar.dart';
import 'note_card.dart' show formatTimestamp, shortNpub;

class ArticleCard extends StatelessWidget {
  const ArticleCard({
    super.key,
    required this.article,
    required this.profile,
    required this.provenance,
    required this.loadImages,
  });

  final ArticleData article;
  final ProfileMetadata? profile;
  final String provenance;
  final bool loadImages;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final event = article.event;
    final npub = event.authorNpub;
    final name = profile?.bestName ?? shortNpub(npub);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ArticleDetailPage(article: article, profile: profile),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.article_outlined,
                    size: 16, color: tokens.accentPrimary),
                const SizedBox(width: 6),
                Text(
                  'Article',
                  style: textTheme.labelMedium?.copyWith(
                    color: tokens.accentPrimary,
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Text(article.title,
                  style: textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold)),
              if (article.summary != null) ...[
                const SizedBox(height: 6),
                Text(
                  article.summary!,
                  style:
                      textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
                ),
              ],
              const SizedBox(height: 12),
              Row(children: [
                MolStrAvatar(
                    name: name,
                    picture: profile?.picture,
                    loadImages: loadImages,
                    radius: 14),
                const SizedBox(width: 8),
                Expanded(child: Text(name, overflow: TextOverflow.ellipsis)),
                Text(
                  formatTimestamp(event.createdAt),
                  style: tabularStyle(
                    tokens.mono.copyWith(
                      fontSize: 11,
                      color: tokens.textMuted,
                    ),
                  ),
                ),
              ]),
              if (provenance.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(provenance, style: textTheme.bodySmall),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class ArticleDetailPage extends StatelessWidget {
  const ArticleDetailPage({super.key, required this.article, this.profile});

  final ArticleData article;
  final ProfileMetadata? profile;

  @override
  Widget build(BuildContext context) {
    final event = article.event;
    final npub = event.authorNpub;
    final name = profile?.bestName ?? shortNpub(npub);

    final tokens = context.tokens;
    return Scaffold(
      appBar:
          AppBar(title: Text(article.title, overflow: TextOverflow.ellipsis)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          ResponsiveCenter(
            maxWidth: MolStrWidths.feedMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(
                  '${formatTimestamp(event.createdAt)} · ${shortNpub(npub)}',
                  style: tabularStyle(
                    tokens.mono.copyWith(color: tokens.textMuted),
                  ),
                ),
                const Divider(height: 32),
                SelectableText(event.content,
                    style: Theme.of(context).textTheme.bodyLarge),
                const SizedBox(height: 16),
                Text(
                  'Markdown formatting and images render as plain text in this '
                  'MolStr version.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
