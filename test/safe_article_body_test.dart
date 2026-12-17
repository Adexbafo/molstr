import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
      'reader formats headings and folds embedded markup without networking',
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
    await tester.tap(find.text('Embedded markup (not rendered)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('onerror='), findsOneWidget);
    expect(network.attempts, 0);
    await tester.tap(find.text('Show article source'));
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
    expect(find.text('Embedded markup (not rendered)'), findsNothing);
  });

  testWidgets('reader source toggle resets on content replacement',
      (tester) async {
    await _show(tester, '# First');
    await tester.tap(find.text('Show article source'));
    await tester.pump();
    expect(find.text('# First'), findsOneWidget);
    await _show(tester, '# Second');
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Back to reader'), findsNothing);
  });

  testWidgets('large preview is bounded but original source is preserved',
      (tester) async {
    final raw = List.filled(300, 'A paragraph.').join('\n\n');
    await _show(tester, raw);
    expect(find.textContaining('Reader preview limited.'), findsOneWidget);
    expect(find.text('A paragraph.'), findsNWidgets(256));
    await tester.tap(find.text('Show article source'));
    await tester.pump();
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
