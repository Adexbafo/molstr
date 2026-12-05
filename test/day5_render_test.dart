import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:molstr/ui/render/poll_card.dart';
import 'package:molstr/ui/render/note_text.dart';
import 'package:molstr/ui/widgets/nip05_badge.dart';

void main() {
  final event = NostrEvent.sign(
    privateKeyHex: List.filled(32, '77').join(),
    kind: 1,
    content: '${List.filled(550, 'x').join()} END',
    createdAt: 1700000000,
  );

  testWidgets('long note expands and collapses', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: NoteCard(
          event: event, profile: null, provenance: '', loadImages: false),
    ))));
    expect(find.text('Read more'), findsOneWidget);
    expect(tester.widget<NoteText>(find.byType(NoteText)).content,
        isNot(contains('END')));
    await tester.tap(find.text('Read more'));
    await tester.pump();
    expect(find.text('Read less'), findsOneWidget);
    expect(tester.widget<NoteText>(find.byType(NoteText)).content,
        contains('END'));
    await tester.tap(find.text('Read less'));
    await tester.pump();
    expect(find.text('Read more'), findsOneWidget);
  });

  testWidgets('poll uses NoteText and displays NIP-05', (tester) async {
    final pollEvent = NostrEvent.sign(
      privateKeyHex: List.filled(32, '77').join(),
      kind: 1068,
      content: 'Test #nostr',
      createdAt: 1700000000,
    );
    final profile = ProfileMetadata(
        pubkey: pollEvent.pubkey,
        createdAt: 0,
        displayName: 'Tester',
        nip05: 'alice@example.test');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: PollCard(
          poll: PollData(
              event: pollEvent,
              options: const [PollOption(0, 'Yes')],
              multipleChoice: false),
          profile: profile,
          provenance: '',
          loadImages: false),
    ))));
    await tester.pump();
    expect(find.byType(NoteText), findsOneWidget);
    expect(find.byType(Nip05Badge), findsOneWidget);
    expect(find.text('Results appear after you vote or the poll closes.'),
        findsOneWidget);
    expect(find.text('Voters'), findsNothing);
  });
}
