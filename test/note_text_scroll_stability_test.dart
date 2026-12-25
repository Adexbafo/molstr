import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/render/note_text.dart';

Widget _app(
  String content, {
  Color accent = Colors.purple,
  TextStyle? style,
  bool selectable = true,
  ScrollController? controller,
}) =>
    MaterialApp(
      theme: ThemeData(
        colorScheme:
            ColorScheme.fromSeed(seedColor: accent).copyWith(primary: accent),
      ),
      home: Scaffold(
        body: ListView(
          controller: controller,
          children: [
            NoteText(
              key: const ValueKey('note-text'),
              content: content,
              style: style,
              selectable: selectable,
              loadImages: false,
            ),
            const SizedBox(height: 1500),
          ],
        ),
      ),
    );

TextSpan _span(WidgetTester tester) =>
    tester.widget<SelectableText>(find.byType(SelectableText)).textSpan!;

TextSpan _link(TextSpan span) => span.children!
    .whereType<TextSpan>()
    .firstWhere((child) => child.recognizer != null);

void main() {
  testWidgets(
      'clickable note links keep accent and explicitly suppress underlines',
      (tester) async {
    await tester.pumpWidget(_app('Read https://example.com/page.',
        style: const TextStyle(decoration: TextDecoration.underline)));
    final link = _link(_span(tester));
    expect(link.text, 'https://example.com/page');
    expect(link.style!.decoration, TextDecoration.none);
    expect(link.style!.color, Colors.purple);
    expect(link.recognizer, isNotNull);
    expect(_span(tester).toPlainText(includeSemanticsLabels: true),
        'Read https://example.com/page.');
  });

  testWidgets('selectable note leaves drag scrolling to the surrounding list',
      (tester) async {
    await tester.pumpWidget(_app('Selectable body text'));
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.scrollPhysics, isA<NeverScrollableScrollPhysics>());
    expect(text.enableInteractiveSelection, isTrue);
  });

  testWidgets('swipes starting on long text move the parent both directions',
      (tester) async {
    final controller = ScrollController();
    final content =
        List.generate(60, (i) => 'Line $i of a long note.').join('\n');
    await tester.pumpWidget(_app(content, controller: controller));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(180, 230), const Offset(0, -140));
    await tester.pumpAndSettle();
    final afterUp = controller.offset;
    expect(afterUp, greaterThan(0));
    await tester.dragFrom(const Offset(180, 230), const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(controller.offset, lessThan(afterUp));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('unchanged content retains spans and link recognizers on rebuild',
      (tester) async {
    const content = 'Read https://example.com/page #custom';
    await tester.pumpWidget(_app(content));
    final old = _span(tester);
    final recognizer = _link(old).recognizer;
    expect(recognizer, isNotNull);
    await tester.pumpWidget(_app(content));
    final next = _span(tester);
    expect(next.children, same(old.children));
    expect(_link(next).recognizer, same(recognizer));
    expect(tester.takeException(), isNull);
  });

  testWidgets('changed content reparses links instead of showing stale text',
      (tester) async {
    await tester.pumpWidget(_app('Old https://example.com/old'));
    final old = _link(_span(tester)).recognizer;
    await tester.pumpWidget(_app('New https://example.com/new'));
    final next = _span(tester);
    expect(next.toPlainText(), 'New https://example.com/new');
    expect(_link(next).recognizer, isNot(same(old)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('accent changes update cached link and hashtag styles',
      (tester) async {
    const content = 'Read https://example.com/page #custom';
    await tester.pumpWidget(_app(content, accent: Colors.purple));
    expect(_link(_span(tester)).style!.color, Colors.purple);
    await tester.pumpWidget(_app(content, accent: Colors.teal));
    await tester.pumpAndSettle();
    final next = _span(tester);
    expect(_link(next).style!.color, Colors.teal);
    final tag = next.children!
        .whereType<TextSpan>()
        .firstWhere((child) => child.text == '#custom');
    expect(tag.style!.color, Colors.teal);
  });

  testWidgets('base style updates without reparsing unchanged child spans',
      (tester) async {
    const content = 'Body https://example.com/page';
    await tester
        .pumpWidget(_app(content, style: const TextStyle(fontSize: 18)));
    final old = _span(tester);
    await tester
        .pumpWidget(_app(content, style: const TextStyle(fontSize: 24)));
    final next = _span(tester);
    expect(next.style!.fontSize, 24);
    expect(next.children, same(old.children));
  });

  testWidgets('media remains opt-in and nonselectable rendering still works',
      (tester) async {
    const content = 'https://example.com/photo.jpg';
    await tester.pumpWidget(_app(content));
    expect(find.byType(Image), findsNothing);
    await tester.pumpWidget(_app(content, selectable: false));
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(
      find.byWidgetPredicate((widget) =>
          widget is Text && widget.textSpan?.toPlainText() == content),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
