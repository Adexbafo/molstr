import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/wallet/monero_wallet_section.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';

// Existing-style, public test-only Nostr signing keys. No live accounts.
const _key = '1111111111111111111111111111111111111111111111111111111111111111';
const _otherKey =
    '2222222222222222222222222222222222222222222222222222222222222222';
final _addresses =
    (jsonDecode(File('test/fixtures/monero_addresses.json').readAsStringSync())
            as Map)
        .cast<String, String>();
final _old = _addresses['standard']!;
final _next = _addresses['integrated']!;
Map<String, dynamic> get _fields => {
      'name': 'Alice',
      'about': 'Keep this',
      'picture': 'https://example.com/p.png',
      'lud16': 'alice@example.com',
      'monero_address': _old,
      'custom': {
        'enabled': true,
        'items': [1, 'two', null]
      },
    };
NostrEvent _profile(
        {String? content,
        String key = _key,
        int kind = 0,
        int time = 1700000000}) =>
    NostrEvent.sign(
        privateKeyHex: key,
        kind: kind,
        content: content ?? jsonEncode(_fields),
        tags: const [
          ['custom-tag', 'keep']
        ],
        createdAt: time);

class _Identity extends IdentityService {
  String key = _key;
  int generation = 0;
  bool mutating = false;
  int signs = 0;
  Future<NostrEvent> Function(NostrEvent)? signedHook;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => mutating;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _profile(key: key).pubkey, npub: 'test-only');
  @override
  Future<NostrEvent> signEvent(
      {required int kind,
      required String content,
      List<List<String>> tags = const [],
      int? createdAt}) async {
    signs++;
    final event = NostrEvent.sign(
        privateKeyHex: key,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: createdAt ?? 1800000000);
    return signedHook == null ? event : signedHook!(event);
  }
}

class _Relay extends RelayService {
  List<NostrEvent> events = [_profile()];
  bool reached = true;
  bool queryThrows = false;
  final published = <NostrEvent>[];
  Map<String, String> acknowledgments = {'wss://relay.example': 'ok'};
  Future<void> Function()? queryHook;
  Future<Map<String, String>> Function()? publishHook;
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays,
      {Duration timeout = const Duration(seconds: 6)}) async {
    queries++;
    await queryHook?.call();
    if (queryThrows) throw StateError('offline');
    return RelayQueryResult(events: events, respondingRelays: reached ? 1 : 0);
  }

  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 6),
      void Function(String relay, String result)? onRelayResult}) async {
    published.add(event);
    return publishHook == null ? acknowledgments : publishHook!();
  }
}

Future<void> _mount(
    WidgetTester tester, _Identity identity, _Relay relay) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
      home: Scaffold(
          body: MoneroWalletSection(
              identityService: identity,
              relayService: relay,
              relays: const ['wss://relay.example']))));
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, bool remove) async {
  final button =
      find.widgetWithText(OutlinedButton, remove ? 'Remove' : 'Edit');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  if (!remove) await tester.enterText(find.byType(TextField), _next);
}

Future<void> _submit(WidgetTester tester, bool remove) async {
  await tester
      .tap(find.widgetWithText(FilledButton, remove ? 'Remove' : 'Save'));
  await tester.pumpAndSettle();
}

void main() {
  for (final remove in [false, true]) {
    final action = remove ? 'remove' : 'edit';
    testWidgets('$action preserves unrelated metadata and existing tags',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      await _submit(tester, remove);
      expect(relay.published, hasLength(1));
      final event = relay.published.single;
      final expected = _fields;
      if (remove) {
        expected.remove('monero_address');
      } else {
        expected['monero_address'] = _next;
      }
      expect(jsonDecode(event.content), expected);
      expect(event.tags, _profile().tags);
      expect(event.verify(), isTrue);
      expect(tester.takeException(), isNull);
    });
    for (final invalid in [
      'offline',
      'empty',
      'malformed',
      'not-object',
      'wrong-author',
      'wrong-kind',
      'query-error',
      'bad-signature',
      'future-profile'
    ]) {
      testWidgets(
          '$action refuses $invalid profile without signing or publishing',
          (tester) async {
        final identity = _Identity();
        final relay = _Relay();
        await _mount(tester, identity, relay);
        await _open(tester, remove);
        switch (invalid) {
          case 'offline':
            relay.reached = false;
          case 'empty':
            relay.events = [];
          case 'malformed':
            relay.events = [_profile(content: '{')];
          case 'not-object':
            relay.events = [_profile(content: '[]')];
          case 'wrong-author':
            relay.events = [_profile(key: _otherKey)];
          case 'wrong-kind':
            relay.events = [_profile(kind: 1)];
          case 'query-error':
            relay.queryThrows = true;
          case 'bad-signature':
            final good = _profile();
            relay.events = [
              NostrEvent(
                  id: good.id,
                  pubkey: good.pubkey,
                  createdAt: good.createdAt,
                  kind: good.kind,
                  tags: good.tags,
                  content: good.content,
                  sig: '0' * 128)
            ];
          case 'future-profile':
            relay.events = [
              _profile(
                  time: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600)
            ];
        }
        await _submit(tester, remove);
        expect(identity.signs, 0);
        expect(relay.published, isEmpty);
        expect(tester.widget<MolStrQrBox>(find.byType(MolStrQrBox)).data, _old);
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('$action rejects account switch during confirmation',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      identity.key = _otherKey;
      identity.generation++;
      await _submit(tester, remove);
      expect(identity.signs, 0);
      expect(relay.published, isEmpty);
    });
    testWidgets('$action rejects account switch while reading profile',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      relay.queryHook = () async {
        identity.key = _otherKey;
        identity.generation++;
      };
      await _submit(tester, remove);
      expect(identity.signs, 0);
      expect(relay.published, isEmpty);
    });
    testWidgets('$action rejects account ABA change during signing',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      identity.signedHook = (event) async {
        identity.generation += 2;
        return event;
      };
      await _submit(tester, remove);
      expect(identity.signs, 1);
      expect(relay.published, isEmpty);
    });
    testWidgets('$action rejects altered signer result', (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      identity.signedHook = (event) async =>
          _profile(content: '{"name":"replaced"}', time: event.createdAt);
      await _submit(tester, remove);
      expect(identity.signs, 1);
      expect(relay.published, isEmpty);
    });
    testWidgets(
        '$action does not claim local save without relay acknowledgment',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, remove);
      relay.acknowledgments = {};
      await _submit(tester, remove);
      expect(relay.published, hasLength(1));
      expect(find.text(_old), findsOneWidget);
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(find.textContaining('Profile update outcome is unconfirmed.'),
          findsOneWidget);
    });
  }
  testWidgets('failed initial load is recoverable through explicit reload',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay()..queryThrows = true;
    await _mount(tester, identity, relay);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Could not safely load'), findsOneWidget);
    expect(find.byType(MolStrQrBox), findsNothing);
    relay.queryThrows = false;
    await tester.tap(find.text('Reload profile'));
    await tester.pumpAndSettle();
    expect(tester.widget<MolStrQrBox>(find.byType(MolStrQrBox)).data, _old);
    expect(identity.signs, 0);
    expect(relay.published, isEmpty);
  });
  testWidgets(
      'newest fetched profile wins and malformed newest is not replaced by older data',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    final newer = _fields..['name'] = 'Latest name';
    relay.events = [
      _profile(),
      _profile(content: jsonEncode(newer), time: 1700000010)
    ];
    await _submit(tester, false);
    expect(jsonDecode(relay.published.single.content)['name'], 'Latest name');
    await _open(tester, false);
    relay.events = [_profile(), _profile(content: '{', time: 1700000020)];
    await _submit(tester, false);
    expect(identity.signs, 1);
    expect(relay.published, hasLength(1));
  });
  testWidgets('invalid address and dialog cancellation never sign or publish',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    await tester.enterText(find.byType(TextField), '4${'A' * 94}');
    await _submit(tester, false);
    await _open(tester, false);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await _open(tester, true);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(identity.signs, 0);
    expect(relay.published, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets('captured repeated edit callback opens only one dialog',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    final edit = tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Edit'))
        .onPressed!;
    edit();
    edit();
    await tester.pumpAndSettle();
    expect(find.text('Monero receiving address'), findsOneWidget);
    await tester.enterText(find.byType(TextField), _next);
    await _submit(tester, false);
    expect(identity.signs, 1);
    expect(relay.published, hasLength(1));
  });
  testWidgets('disposal while signer is pending prevents publication',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    final pending = Completer<NostrEvent>();
    NostrEvent? signed;
    await _mount(tester, identity, relay);
    await _open(tester, false);
    identity.signedHook = (event) {
      signed = event;
      return pending.future;
    };
    await _submit(tester, false);
    expect(signed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(signed!);
    await tester.pumpAndSettle();
    expect(relay.published, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'uncertain publication blocks another change until explicit reload',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    relay.publishHook = () async => throw StateError('unknown');
    await _submit(tester, false);
    expect(relay.published, hasLength(1));
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Edit'))
            .onPressed,
        isNull);
    relay.publishHook = null;
    await tester.ensureVisible(find.text('Reload profile'));
    await tester.tap(find.text('Reload profile'));
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsOneWidget);
    expect(relay.published, hasLength(1));
  });
  testWidgets(
      'account change during cancel leaves old receiving QR unavailable',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    identity.key = _otherKey;
    identity.generation++;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(identity.signs, 0);
    expect(relay.published, isEmpty);
  });
  testWidgets('credential mutation already in progress blocks a new dialog',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    identity.mutating = true;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Monero receiving address'), findsNothing);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(identity.signs, 0);
    expect(relay.published, isEmpty);
  });
  for (final mismatch in ['author', 'tags', 'timestamp', 'signature']) {
    testWidgets('unexpected signer $mismatch is rejected before publication',
        (tester) async {
      final identity = _Identity();
      final relay = _Relay();
      await _mount(tester, identity, relay);
      await _open(tester, false);
      identity.signedHook = (event) async {
        if (mismatch == 'signature') {
          return NostrEvent(
              id: event.id,
              pubkey: event.pubkey,
              createdAt: event.createdAt,
              kind: event.kind,
              tags: event.tags,
              content: event.content,
              sig: '0' * 128);
        }
        return NostrEvent.sign(
            privateKeyHex: mismatch == 'author' ? _otherKey : _key,
            kind: event.kind,
            content: event.content,
            tags: mismatch == 'tags' ? [] : event.tags,
            createdAt: mismatch == 'timestamp'
                ? event.createdAt + 1
                : event.createdAt);
      };
      await _submit(tester, false);
      expect(identity.signs, 1);
      expect(relay.published, isEmpty);
    });
  }
  testWidgets(
      'missing initial profile requires explicit profile creation elsewhere',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay()..events = [];
    await _mount(tester, identity, relay);
    expect(find.textContaining('create one in Profile first'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Add Monero address'))
            .onPressed,
        isNull);
    expect(identity.signs, 0);
    expect(relay.published, isEmpty);
  });
  testWidgets('equal-timestamp profiles use deterministic lowest event id',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    final a = _profile(content: jsonEncode(_fields..['name'] = 'A'));
    final b = _profile(content: jsonEncode(_fields..['name'] = 'B'));
    relay.events = [b, a];
    final expected = a.id.compareTo(b.id) < 0 ? 'A' : 'B';
    await _submit(tester, false);
    expect(jsonDecode(relay.published.single.content)['name'], expected);
  });
  testWidgets('account change after publication does not display stale success',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    await _open(tester, false);
    relay.publishHook = () async {
      identity.key = _otherKey;
      identity.generation++;
      return {'wss://relay.example': 'ok'};
    };
    await _submit(tester, false);
    expect(relay.published, hasLength(1));
    expect(find.textContaining('Profile update accepted by'), findsNothing);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(find.text(_old), findsOneWidget);
  });
  testWidgets(
      'receiving copy checks active account and ignores stale callbacks',
      (tester) async {
    final identity = _Identity();
    final relay = _Relay();
    await _mount(tester, identity, relay);
    final writes = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') writes.add(call.arguments);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final copy = tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
        .onPressed!;
    copy();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect((writes.single as Map)['text'], _old);
    await _open(tester, false);
    copy();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    await _submit(tester, false);
    copy();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    final nextCopy = tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
        .onPressed!;
    identity.key = _otherKey;
    identity.generation++;
    nextCopy();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(find.byType(MolStrQrBox), findsNothing);
  });
}
