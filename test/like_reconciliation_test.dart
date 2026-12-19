import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/render/note_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _key(String byte) => List.filled(32, byte).join();
NostrEvent _signed(String byte, int kind, String content,
        {List<List<String>> tags = const []}) =>
    NostrEvent.sign(privateKeyHex: _key(byte), kind: kind,
        content: content, tags: tags, createdAt: 1700000000);
final _note = _signed('77', 1, 'Target');
final _me = _signed('11', 1, '').pubkey;
final _other = _signed('22', 1, '').pubkey;
final _third = _signed('33', 1, '').pubkey;

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _me, npub: Nip19.npubFromHex(_me));
  @override
  Future<NostrEvent> signEvent({required int kind, required String content,
    List<List<String>> tags = const [], int? createdAt}) async =>
      _signed('11', kind, content, tags: tags);
}

class _Relay extends RelayService {
  int publishes = 0;
  Completer<Map<String, String>>? pending;
  @override
  Future<Map<String, String>> publishEvent(NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String relay, String status)? onRelayResult}) async {
    publishes++;
    if (pending != null) return pending!.future;
    return const {'wss://example.invalid': 'ok'};
  }
}

NoteEngagement _counts(Set<String> authors) => NoteEngagement(
  replies: 0, likes: authors.length, reposts: 0, likeAuthors: authors,
);

Interactions _scope(SharedPreferences prefs, _Identity identity, _Relay relay,
    {String? viewer}) => Interactions(
  identityService: identity, relayService: relay,
  relays: const ['wss://example.invalid'], preferences: prefs, canSign: true,
  moderationViewer: (pubkey: viewer ?? _me, loading: false,
      generation: identity.mutationGeneration),
);

Future<void> _show(WidgetTester tester, Interactions interactions,
    NoteEngagement? counts, {NostrEvent? note}) async {
  await tester.pumpWidget(MaterialApp(home: InteractionsScope(
    interactions: interactions,
    child: Scaffold(body: NoteActionBar(event: note ?? _note, profile: null,
        loadImages: false, engagement: counts)),
  )));
  await tester.pump();
}

Finder _button() => find.byWidgetPredicate((widget) => widget is Tooltip &&
    (widget.message?.startsWith('Like') ?? false));
String? _displayed(WidgetTester tester) {
  final texts = tester.widgetList<Text>(find.descendant(
      of: _button(), matching: find.byType(Text)));
  return texts.isEmpty ? null : texts.single.data;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('tally carries immutable unique like-author membership', () {
    final like = _signed('11', 7, '+', tags: [['e', _note.id]]);
    final next = tallyNoteEngagement(noteIds: [_note.id],
        verifiedEvents: [like, like])[_note.id]!;
    expect(next.likes, 1);
    expect(next.likeAuthors, {_me});
    expect(() => next.likeAuthors!.add(_other), throwsUnsupportedError);
  });

  testWidgets('first snapshot containing our accepted like is not doubled',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final scope = _scope(prefs, _Identity(), _Relay());
    await _show(tester, scope, null);
    await tester.tap(_button());
    await tester.pumpAndSettle();
    expect(_displayed(tester), '1');
    await _show(tester, scope, _counts({_me}));
    expect(_displayed(tester), '1');
  });

  testWidgets('another author count increase does not retire our local like',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final scope = _scope(prefs, _Identity(), _Relay());
    await _show(tester, scope, _counts({_other}));
    await tester.tap(_button());
    await tester.pumpAndSettle();
    expect(_displayed(tester), '2');
    await _show(tester, scope, _counts({_other, _third}));
    expect(_displayed(tester), '3');
    await _show(tester, scope, _counts({_other, _third, _me}));
    expect(_displayed(tester), '3');
    await _show(tester, scope, _counts({_other}));
    expect(_displayed(tester), '2');
  });

  testWidgets('observed own like marks heart and prevents duplicate publication',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay();
    await _show(tester, _scope(prefs, _Identity(), relay), _counts({_me}));
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    await tester.tap(_button());
    await tester.pump();
    expect(relay.publishes, 0);
    expect(_displayed(tester), '1');
  });

  test('accepted markers are account scoped and legacy globals are not assigned',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(Interactions.likedKey, [_note.id]);
    final identity = _Identity();
    final relay = _Relay();
    final mine = _scope(prefs, identity, relay);
    expect(mine.isLiked(_note.id), isFalse);
    final result = await mine.likeWithResult(_note);
    expect(result.authorPubkey, _me);
    expect(result.acceptedRelays, 1);
    expect(mine.isLiked(_note.id), isTrue);
    expect(_scope(prefs, identity, relay, viewer: _other).isLiked(_note.id), isFalse);
    await mine.clearLocalState();
    expect(mine.isLiked(_note.id), isFalse);
    expect(prefs.containsKey(Interactions.likedKey), isFalse);
  });

  testWidgets('a rapid second tap cannot publish while the first is pending',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay()..pending = Completer<Map<String, String>>();
    await _show(tester, _scope(prefs, _Identity(), relay), _counts({}));
    await tester.tap(_button());
    await tester.pump();
    await tester.tap(_button());
    await tester.pump();
    expect(relay.publishes, 1);
    relay.pending!.complete({'wss://example.invalid': 'ok'});
    await tester.pumpAndSettle();
    expect(_displayed(tester), '1');
  });

  testWidgets('late publication cannot add its delta to a different note',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay()..pending = Completer<Map<String, String>>();
    final scope = _scope(prefs, _Identity(), relay);
    await _show(tester, scope, _counts({}));
    await tester.tap(_button());
    await tester.pump();
    await _show(tester, scope, _counts({}), note: _signed('66', 1, 'Other target'));
    relay.pending!.complete({'wss://example.invalid': 'ok'});
    await tester.pumpAndSettle();
    expect(_displayed(tester), '0');
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
