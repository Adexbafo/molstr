import 'package:flutter/material.dart';

/// A deliberately small text-only reader, not an HTML sanitizer or browser.
/// Recognizes Markdown headings and fenced code. Paragraphs containing HTML
/// are folded as inert source; nothing here creates links, images or a WebView.
/// Original signed content remains available unchanged via Show article source.
class SafeArticleBody extends StatefulWidget {
  const SafeArticleBody({super.key, required this.content});
  final String content;

  @override
  State<SafeArticleBody> createState() => _SafeArticleBodyState();
}

class _SafeArticleBodyState extends State<SafeArticleBody> {
  bool _source = false;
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
      _source = false;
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
    final markup = RegExp(r'<\s*(?:/?[a-zA-Z][\w:-]*(?:\s|/?>)|!--|!DOCTYPE)',
        caseSensitive: false);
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
      final trimmed = line.trimLeft();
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          'Text-only reader. Embedded HTML is folded, not rendered. '
          'Links and images are not loaded.',
          style: theme.bodySmall),
      TextButton.icon(
        onPressed: () => setState(() => _source = !_source),
        icon: Icon(_source ? Icons.article_outlined : Icons.code),
        label: Text(_source ? 'Back to reader' : 'Show article source'),
      ),
      if (_source)
        _text(
            widget.content, theme.bodyMedium?.copyWith(fontFamily: 'monospace'))
      else ...[
        if (_limited)
          const Text(
              'Reader preview limited. Show article source for the complete content.'),
        for (var i = 0; i < _blocks.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: switch (_blocks[i].kind) {
              'markup' => ExpansionTile(
                  key: ValueKey('article-markup-$i'),
                  title: const Text('Embedded markup (not rendered)'),
                  subtitle: const Text('Expand to inspect as text only'),
                  maintainState: false,
                  children: [
                    _text(_blocks[i].text,
                        theme.bodySmall?.copyWith(fontFamily: 'monospace'))
                  ],
                ),
              'heading' => _text(
                  _blocks[i].text.substring(_blocks[i].headingEnd),
                  theme.titleLarge),
              'code' => _text(_blocks[i].text,
                  theme.bodyMedium?.copyWith(fontFamily: 'monospace')),
              _ => _text(_blocks[i].text, theme.bodyLarge),
            },
          ),
      ],
    ]);
  }
}

class _Block {
  const _Block(this.text, this.kind, this.headingEnd);
  final String text;
  final String kind;
  final int headingEnd;
}
