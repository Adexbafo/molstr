import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/http_url_policy.dart';
import 'html_article_text.dart';
import 'article_remote_image.dart';
import '../../core/network/tor_proxy_service.dart';

/// A bounded Markdown reader, not an HTML sanitizer or browser.
/// Recognizes Markdown headings and fenced code. Paragraphs containing HTML
/// are projected to inert text formatting. Links require confirmation; images require individual taps.
/// Source is an explicit, separate inert-text view, never an inline HTML pane.
class SafeArticleBody extends StatefulWidget {
  const SafeArticleBody({super.key, required this.content});
  final String content;

  @override
  State<SafeArticleBody> createState() => _SafeArticleBodyState();
}

class _SafeArticleBodyState extends State<SafeArticleBody> {
  int _readerGeneration = 0;
  late List<_Block> _blocks;
  late bool _limited;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(covariant SafeArticleBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content) {
      ++_readerGeneration;
      _parse();
    }
  }

  void _parse() {
    const maxChars = 128000;
    const maxBlocks = 256;
    _limited = widget.content.length > maxChars;
    final text = widget.content
        .substring(0, _limited ? maxChars : widget.content.length)
        .replaceAll('\r\n', '\n');
    final blocks = <_Block>[];
    var paragraph = <String>[];
    String? fence;
    String? rawTag;
    final rawTokens = RegExp(
        r'<\s*(/?)\s*(script|style|iframe|object|template|noscript|textarea|svg|math)\b',
        caseSensitive: false);
    String? rawContext(String line, String? current) {
      for (final token in rawTokens.allMatches(line)) {
        final closing = token[1] == '/';
        final tag = token[2]!.toLowerCase();
        if (current == null && !closing) {
          current = tag;
        } else if (closing && tag == current) {
          current = null;
        }
      }
      return current;
    }

    final markup = RegExp(r'<\s*(?:/?[a-zA-Z][\w:-]*(?:\s|/?>)|!--|!DOCTYPE)',
        caseSensitive: false);
    // Keep an HTML-led article together: blank lines inside scripts/styles must
    // not split their contents into apparent ordinary Markdown paragraphs.
    if (markup.matchAsPrefix(text.trimLeft()) != null) {
      _blocks = [_Block(text, 'markup', 0)];
      return;
    }
    void flush() {
      if (paragraph.isEmpty) return;
      final value = paragraph.join('\n');
      final heading = RegExp(r'^#{1,6}\s+').firstMatch(value);
      blocks.add(_Block(
          value,
          fence != null
              ? 'code'
              : markup.hasMatch(value)
                  ? 'markup'
                  : heading != null
                      ? 'heading'
                      : 'text',
          heading?.end ?? 0));
      paragraph = [];
    }

    for (final line in text.split('\n')) {
      if (blocks.length >= maxBlocks) {
        _limited = true;
        break;
      }
      final trimmed = line.trimLeft();
      // Keep dangerous raw HTML together even in Markdown-led articles.
      // Blank lines and Markdown-looking script text must never escape into a
      // separately rendered paragraph. Fenced examples stay literal code.
      if (rawTag != null) {
        paragraph.add(line);
        rawTag = rawContext(line, rawTag);
        if (rawTag == null) flush();
        continue;
      }
      final nextRaw = fence == null ? rawContext(line, null) : null;
      if (nextRaw != null) {
        flush();
        rawTag = nextRaw;
        paragraph.add(line);
        continue;
      }
      if (fence == null &&
          (trimmed.startsWith('```') || trimmed.startsWith('~~~'))) {
        flush();
        fence = trimmed.substring(0, 3);
      } else if (fence != null && trimmed.startsWith(fence)) {
        flush();
        fence = null;
      } else if (fence == null && line.trim().isEmpty) {
        flush();
      } else {
        paragraph.add(line);
      }
      if (blocks.length >= maxBlocks) {
        _limited = true;
        break;
      }
    }
    if (blocks.length < maxBlocks) flush();
    _blocks = blocks;
  }

  Widget _text(String text, TextStyle? style) => SelectableText(text,
      style: style, scrollPhysics: const NeverScrollableScrollPhysics());

  Future<void> _openLink(String? href) async {
    final url = href == null
        ? null
        : tryNormalizeRemoteHttpsUrl(href,
            allowOnion: TorProxyService.isTorRoutingActive);
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Only secure public HTTPS links can be opened.')));
      return;
    }
    final allow = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('Open article link externally?'),
                content: Text(
                    '$url\n\nYour browser may reveal your IP address and is not protected by MolStr’s Tor setting.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Cancel')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Open browser'))
                ]));
    if (allow != true || !mounted) return;
    try {
      final opened =
          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened) throw StateError('No browser');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open the browser.')));
      }
    }
  }

  Future<void> _showSource() async {
    final original = widget.content;
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('Original article source')),
            body:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                      'Untrusted source shown as inert text only. Do not run embedded scripts or paste this into a browser console.')),
              Expanded(
                  child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: SelectableText(original,
                          style: const TextStyle(fontFamily: 'monospace'),
                          scrollPhysics:
                              const NeverScrollableScrollPhysics()))),
            ]))));
  }

  Widget _markdown(String data, int index) => MarkdownBody(
        key: ValueKey((_readerGeneration, index)),
        data: data,
        selectable: false,
        onTapLink: (_, href, __) => _openLink(href),
        imageBuilder: (uri, title, alt) =>
            ArticleRemoteImage(url: uri.toString(), alt: alt),
        styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
            a: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                decoration: TextDecoration.none)),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return SelectionArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
            child:
                Text('Images load only when tapped.', style: theme.bodySmall)),
        PopupMenuButton<String>(
            tooltip: 'More article options',
            onSelected: (_) => _showSource(),
            itemBuilder: (_) => const [
                  PopupMenuItem(
                      value: 'source',
                      child: Text('View original source (text only)'))
                ]),
      ]),
      if (_limited)
        const Text(
            'Reader preview limited. Use the article menu to view the complete original source.'),
      for (var i = 0; i < _blocks.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: switch (_blocks[i].kind) {
            'markup' => _markdown(
                htmlArticleText(_blocks[i].text, includeImages: true), i),
            'heading' => _text(_blocks[i].text.substring(_blocks[i].headingEnd),
                theme.titleLarge),
            'code' => _text(_blocks[i].text,
                theme.bodyMedium?.copyWith(fontFamily: 'monospace')),
            _ => _markdown(_blocks[i].text, i),
          },
        ),
    ]));
  }
}

class _Block {
  const _Block(this.text, this.kind, this.headingEnd);
  final String text;
  final String kind;
  final int headingEnd;
}
