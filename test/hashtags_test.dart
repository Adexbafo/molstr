import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:molstr/core/text/hashtags.dart';
import 'package:molstr/ui/render/note_text.dart';

void main() {
  test('hashtags are unique and lowercased in order', () {
    expect(
      Hashtags.extract('MolStr #MolStr is #cool and #molstr again'),
      ['molstr', 'cool'],
    );
  });

  test('no hashtags returns empty', () {
    expect(Hashtags.extract('nothing here'), isEmpty);
  });

  group('NoteText well-known hashtags (day-3 beta #1)', () {
    Future<void> pump(WidgetTester tester, String content) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NoteText(content: content, loadImages: false),
          ),
        ),
      );
    }

    testWidgets('#molstr renders the MolStr brand mark after the tag',
        (tester) async {
      await pump(tester, '#molstr');
      // The well-known tag carries a brand SVG (molstr_icon.svg).
      expect(find.byType(SvgPicture), findsWidgets);
    });

    testWidgets('#nostr renders the Nostr brand mark', (tester) async {
      await pump(tester, '#nostr');
      expect(find.byType(SvgPicture), findsWidgets);
    });

    testWidgets('#bitcoin shows the Bitcoin glyph and #amethyst its mark',
        (tester) async {
      await pump(tester, '#bitcoin #amethyst');
      expect(find.byIcon(Icons.currency_bitcoin), findsOneWidget);
      expect(find.byType(SvgPicture), findsWidgets);
    });

    testWidgets('a generic hashtag shows no brand mark', (tester) async {
      await pump(tester, '#random');
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.byIcon(Icons.currency_bitcoin), findsNothing);
    });
  });
}
