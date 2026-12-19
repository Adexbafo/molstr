import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _author = '2'.padLeft(64, '0');
final _alice = '3'.padLeft(64, '0');
final _bob = '4'.padLeft(64, '0');
final _note = NostrEvent(
  id: '1'.padLeft(64, '0'),
  pubkey: _author,
  createdAt: 100,
  kind: 1,
  tags: const [],
  content: 'Stable visible note',
  sig: ''.padLeft(128, '0'),
);

class _PendingIdentity extends IdentityService {
  final pending = Completer<Identity?>();
  int generation = 0;
  bool mutating = false;

  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => mutating;
  @override
  Future<Identity?> currentIdentity() => pending.future;
}

Future<void> _show(
  WidgetTester tester,
  SharedPreferences prefs,
  _PendingIdentity identity, {
  String? viewer,
  bool loading = false,
  int? generation,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper),
    home: InteractionsScope(
      interactions: Interactions(
        identityService: identity,
        relayService: RelayService(preferences: prefs),
        relays: const [],
        preferences: prefs,
        canSign: false,
        moderationViewer: (
          pubkey: viewer,
          loading: loading,
          generation: generation ?? identity.mutationGeneration,
        ),
      ),
      child: Scaffold(
        body: ListView(children: [
          NoteCard(
            event: _note,
            profile: null,
            provenance: '',
            loadImages: false,
          ),
        ]),
      ),
    ),
  ));
}

void main() {
  testWidgets('unrelated saved blocks do not blank notes on scope rebuild',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'molstr.blocks.v1.$_alice': ['5'.padLeft(64, '0')],
    });
    final prefs = await SharedPreferences.getInstance();
    final identity = _PendingIdentity();
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsOneWidget);
    final textElement = tester.element(find.text('Stable visible note'));

    // The identity storage Future deliberately remains unresolved. Recreating
    // the Interactions scope must not hide/remove a resolved viewer's note.
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsOneWidget);
    expect(tester.element(find.text('Stable visible note')), same(textElement));
    expect(tester.takeException(), isNull);
  });

  testWidgets('snapshot filtering remains account-specific across changes',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'molstr.blocks.v1.$_alice': [_author],
    });
    final prefs = await SharedPreferences.getInstance();
    final identity = _PendingIdentity();
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsNothing);
    await _show(tester, prefs, identity, viewer: _bob);
    expect(find.text('Stable visible note'), findsOneWidget);
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preference updates are applied without async identity reload',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'molstr.blocks.v1.$_alice': ['5'.padLeft(64, '0')],
    });
    final prefs = await SharedPreferences.getInstance();
    final identity = _PendingIdentity();
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsOneWidget);
    await prefs.setStringList('molstr.blocks.v1.$_alice', [_author]);
    await _show(tester, prefs, identity, viewer: _alice);
    expect(find.text('Stable visible note'), findsNothing);
  });

  for (final tag in ['p', 'e']) {
    testWidgets('cached $tag mute remains enforced for the resolved viewer',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'molstr.lists.v1.10000.$tag.$_alice': [
          tag == 'p' ? _author : _note.id,
        ],
      });
      final prefs = await SharedPreferences.getInstance();
      final identity = _PendingIdentity();
      await _show(tester, prefs, identity, viewer: _alice);
      expect(find.text('Stable visible note'), findsNothing);
      await _show(tester, prefs, identity, viewer: _bob);
      expect(find.text('Stable visible note'), findsOneWidget);
    });
  }

  testWidgets('loading, mutation and stale account snapshots fail closed',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'molstr.blocks.v1.$_alice': [_author],
    });
    final prefs = await SharedPreferences.getInstance();
    final identity = _PendingIdentity();
    await _show(tester, prefs, identity, viewer: _bob, loading: true);
    expect(find.text('Stable visible note'), findsNothing);
    identity.mutating = true;
    await _show(tester, prefs, identity, viewer: _bob);
    expect(find.text('Stable visible note'), findsNothing);
    identity.mutating = false;
    identity.generation = 2;
    await _show(tester, prefs, identity, viewer: _bob, generation: 0);
    expect(find.text('Stable visible note'), findsNothing);
    await _show(tester, prefs, identity, viewer: _bob);
    expect(find.text('Stable visible note'), findsOneWidget);
  });
}
