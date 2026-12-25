import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:molstr/ui/render/safe_article_body.dart';

class _NoNetwork extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Article reader must not access the network');
  }
}

Future<void> _show(WidgetTester tester, String content) =>
    tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [SafeArticleBody(content: content)]))));

void main() {
  testWidgets(
      'multiple raw elements on opening and closing lines retain context',
      (tester) async {
    await _show(tester,
        '# Intro\n\n<script>first()</script><script>\n\nneverExposePayload();\n\n</script><style>\n\nneverExposeStyle\n\n</style>\n\nReadable ending.');
    expect(
        find.textContaining('neverExpose', findRichText: true), findsNothing);
    expect(find.textContaining('Readable ending.', findRichText: true),
        findsWidgets);
  });

  for (final tag in [
    'script',
    'style',
    'iframe',
    'object',
    'template',
    'noscript',
    'textarea',
    'svg',
    'math'
  ]) {
    testWidgets('Markdown-led multiline $tag cannot leak across blank lines',
        (tester) async {
      final network = _NoNetwork();
      final previous = HttpOverrides.current;
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = previous);
      await _show(tester,
          '# Ordinary title\n\nBefore text.\n\n<$tag>\n\nneverExposePayload();\n\n</$tag>\n\nAfter text.');
      expect(find.text('Ordinary title'), findsOneWidget);
      expect(find.textContaining('Before text.', findRichText: true),
          findsWidgets);
      expect(
          find.textContaining('After text.', findRichText: true), findsWidgets);
      expect(find.textContaining('neverExposePayload', findRichText: true),
          findsNothing);
      expect(network.attempts, 0);
    });
  }
  testWidgets('unclosed raw script stays inert through EOF', (tester) async {
    await _show(tester,
        '# Intro\n\n<script>\n\nneverExposePayload();\n\n# Fake heading');
    expect(find.textContaining('neverExposePayload', findRichText: true),
        findsNothing);
    expect(find.text('Intro'), findsOneWidget);
  });
  testWidgets('fenced script examples remain readable literal code',
      (tester) async {
    await _show(tester,
        '# Code guide\n\n```html\n<script>\n\nliteralExample();\n\n</script>\n```\n\nReadable ending.');
    expect(find.textContaining('literalExample'), findsOneWidget);
    expect(find.textContaining('Readable ending.', findRichText: true),
        findsWidgets);
  });

  testWidgets(
      'HTML paragraphs, headings, lists and emphasis appear without expanding source',
      (tester) async {
    final network = _NoNetwork();
    final previous = HttpOverrides.current;
    HttpOverrides.global = network;
    addTearDown(() => HttpOverrides.global = previous);
    await _show(tester,
        '<article><h2>Readable HTML title</h2><p>Ordinary <strong>bold</strong> text &amp; more.</p><ul><li>First HTML point</li><li>Second HTML point</li></ul><script>stealSecrets()</script><iframe src="https://example.com/track">Hidden frame</iframe><img src="https://example.com/track.png" onerror="stealSecrets()" alt="Illustration"></article>');
    expect(find.textContaining('Readable HTML title', findRichText: true),
        findsWidgets);
    expect(find.textContaining('First HTML point', findRichText: true),
        findsWidgets);
    expect(find.textContaining('Second HTML point', findRichText: true),
        findsWidgets);
    expect(find.textContaining('stealSecrets()'), findsNothing);
    expect(find.textContaining('Hidden frame'), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(network.attempts, 0);
  });

  testWidgets('HTML-led article retains HTML context across blank lines',
      (tester) async {
    await _show(
        tester,
        '<article><h1>Clean title</h1>\n\n<p>First paragraph.</p>'
        '\n\n<script>\n\nneverShowAttackCode();\n\n</script>'
        '\n\n<p>Last paragraph.</p></article>');
    expect(
        find.textContaining('Clean title', findRichText: true), findsWidgets);
    expect(find.textContaining('Last paragraph.', findRichText: true),
        findsWidgets);
    expect(find.textContaining('neverShowAttackCode'), findsNothing);
    expect(find.textContaining('<article>'), findsNothing);
  });

  testWidgets(
      'rich Markdown renders formatting, lists and safe links without loading images',
      (tester) async {
    final network = _NoNetwork();
    final previous = HttpOverrides.current;
    HttpOverrides.global = network;
    addTearDown(() => HttpOverrides.global = previous);
    await _show(tester,
        '**Bold** and *italic* and `code`.\n\n- First item\n- Second item\n\n> A quotation\n\n![Private alt](https://example.com/image.png)\n\n[Link](https://example.com/article)');
    expect(find.byType(MarkdownBody), findsWidgets);
    expect(find.textContaining('First item', findRichText: true), findsWidgets);
    expect(find.textContaining('quotation', findRichText: true), findsWidgets);
    expect(find.text('Private alt'), findsOneWidget);
    expect(find.text('Tap to load image'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(network.attempts, 0);
    final markdown =
        tester.widgetList<MarkdownBody>(find.byType(MarkdownBody)).last;
    markdown.onTapLink!('Link', 'https://example.com/article', '');
    await tester.pumpAndSettle();
    expect(find.text('Open article link externally?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(network.attempts, 0);
    markdown.onTapLink!('Danger', 'javascript:alert(1)', '');
    await tester.pump();
    expect(find.text('Only secure public HTTPS links can be opened.'),
        findsOneWidget);
  });

  testWidgets('reader formats headings and inert HTML text without networking',
      (tester) async {
    final network = _NoNetwork();
    final previous = HttpOverrides.current;
    HttpOverrides.global = network;
    addTearDown(() => HttpOverrides.global = previous);
    const raw = '# Article title\n\nReadable introduction.\n\n'
        '<div><img src="https://example.invalid/image" onerror="notExecuted()"></div>\n\n'
        'Readable conclusion.';
    await _show(tester, raw);
    expect(find.text('Article title'), findsOneWidget);
    expect(find.text('Readable introduction.'), findsOneWidget);
    expect(find.text('Readable conclusion.'), findsOneWidget);
    expect(find.textContaining('onerror='), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing);
    await tester.tap(find.byTooltip('More article options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View original source (text only)'));
    await tester.pumpAndSettle();
    expect(find.text(raw), findsOneWidget);
    expect(network.attempts, 0);
  });

  testWidgets(
      'fenced code remains literal and ordinary comparisons are not HTML',
      (tester) async {
    await _show(tester, '2 < 3 and 5 > 4.\n\n```html\n<div>Example</div>\n```');
    expect(find.text('2 < 3 and 5 > 4.'), findsOneWidget);
    expect(find.text('<div>Example</div>'), findsOneWidget);
    expect(find.text('Inspect original HTML'), findsNothing);
  });

  testWidgets('reader updates content without an inline source toggle',
      (tester) async {
    await _show(tester, '# First');
    expect(find.text('First'), findsOneWidget);
    await _show(tester, '# Second');
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('First'), findsNothing);
    expect(find.text('Show article source'), findsNothing);
  });

  testWidgets('large preview is bounded but original source is preserved',
      (tester) async {
    final raw = List.filled(300, 'A paragraph.').join('\n\n');
    await _show(tester, raw);
    expect(find.textContaining('Reader preview limited.'), findsOneWidget);
    expect(find.text('A paragraph.'), findsNWidgets(256));
    await tester.tap(find.byTooltip('More article options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View original source (text only)'));
    await tester.pumpAndSettle();
    expect(find.text(raw), findsOneWidget);
  });

  testWidgets('swipes on article text scroll the surrounding reader',
      (tester) async {
    await _show(tester, List.generate(60, (i) => 'Paragraph $i.').join('\n\n'));
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    await tester.dragFrom(const Offset(200, 260), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
    final texts =
        tester.widgetList<SelectableText>(find.byType(SelectableText));
    expect(
        texts.every(
            (text) => text.scrollPhysics is NeverScrollableScrollPhysics),
        isTrue);
  });
}
