import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:molstr/ui/payments/verified_zap_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _own = NostrEvent.sign(
    privateKeyHex: '1a' * 32,
    kind: 1,
    content: 'Readable note',
    createdAt: 1700000000);

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _own.pubkey, npub: _own.authorNpub);
}

Future<void> _show(WidgetTester tester, {bool own = true}) async {
  final identity = _Identity();
  final prefs = await SharedPreferences.getInstance();
  final scope = Interactions(
      identityService: identity,
      relayService: RelayService(),
      preferences: prefs,
      canSign: false,
      relays: const [],
      moderationViewer: (
        pubkey: _own.pubkey,
        loading: false,
        generation: identity.mutationGeneration
      ));
  final event = own
      ? _own
      : NostrEvent.sign(
          privateKeyHex: '2b' * 32,
          kind: 1,
          content: 'Other note',
          createdAt: 1700000000);
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: InteractionsScope(
              interactions: scope,
              child: NoteCard(
                  profile: null,
                  event: event,
                  provenance: '',
                  loadImages: false)))));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('header has one More menu; secondary actions leave footer',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _show(tester);
    expect(find.byTooltip('More note actions'), findsOneWidget);
    expect(find.byTooltip('Copy author npub'), findsNothing);
    expect(find.byIcon(Icons.bookmark_border), findsNothing);
    expect(find.byIcon(Icons.push_pin_outlined), findsNothing);
    expect(find.byType(VerifiedZapButton), findsOneWidget);
    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    expect(
        find.text('Bookmark privately (only you can see it)'), findsOneWidget);
    expect(find.text('Open on njump.me'), findsOneWidget);
    expect(find.text('Copy author npub'), findsOneWidget);
    expect(find.text('Pin to profile (public)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('pin remains restricted to own notes', (tester) async {
    await _show(tester, own: false);
    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    expect(find.text('Pin to profile (public)'), findsNothing);
    expect(find.text('Copy author npub'), findsOneWidget);
  });
  testWidgets('copy npub menu action copies the author, not note ID',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await _show(tester);
    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy author npub'));
    await tester.pumpAndSettle();
    expect(copied, _own.authorNpub);
  });
}
