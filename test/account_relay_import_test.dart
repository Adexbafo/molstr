import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/account_relay_import.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/user_relays.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/features/settings/settings_page.dart';
import 'package:molstr/features/settings/account_relay_import_dialog.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _existing = 'wss://relay.example.com';
const _newUrl = 'wss://added.example.com';
NostrEvent _list(int time, List<String> urls, {String key = '1'}) =>
    NostrEvent.sign(
        privateKeyHex: key * 64,
        kind: 10002,
        content: '',
        createdAt: time,
        tags: urls.map((url) => ['r', url]).toList());
final _pubkey = _list(1, []).pubkey;

class _Relay extends RelayService {
  _Relay(this.byRelay, SharedPreferences prefs) : super(preferences: prefs);
  final Map<String, List<NostrEvent>> byRelay;
  final calls = <List<String>>[];
  final failing = <String>{};
  int publications = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    calls.add([...relays]);
    if (failing.contains(relays.single)) throw StateError('Lookup unavailable');
    return RelayQueryResult(
        events: byRelay[relays.single] ?? [], respondingRelays: 1);
  }

  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String, String)? onRelayResult}) async {
    publications++;
    return {};
  }
}

class _Identity extends IdentityService {
  int generation = 0;
  @override
  int get mutationGeneration => generation;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _pubkey, npub: Nip19.npubFromHex(_pubkey));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
      'import compares independent relay responses and picks newest author list',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay({
      _existing: [
        _list(10, [_existing])
      ],
      'wss://directory.example.com': [
        _list(20, [_existing, _newUrl]),
        _list(99, ['wss://wrong.example.com'], key: '2')
      ],
    }, prefs);
    final report = await inspectAccountRelayImport(
        service: relay,
        pubkey: _pubkey,
        selected: [_existing],
        directories: ['wss://directory.example.com']);
    expect(report.event!.createdAt, 20);
    expect(accountRelayAdditions(report.list!, [_existing]), [_newUrl]);
    expect(report.responded, hasLength(2));
    expect(relay.calls.every((call) => call.length == 1), isTrue);
    expect(relay.calls.expand((call) => call), isNot(contains(_newUrl)));
    expect(relay.publications, 0);
  });

  test('older list is not unioned into newest observed replacement', () async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay({
      _existing: [
        _list(10, [_existing]),
        _list(20, [_newUrl])
      ]
    }, prefs);
    final report = await inspectAccountRelayImport(
        service: relay,
        pubkey: _pubkey,
        selected: [_existing],
        directories: []);
    expect(report.list!.relaysForReading(), [_newUrl]);
  });

  test('lookup failures and empty successful lookup stay distinguishable',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay({}, prefs)..failing.add(_existing);
    final report = await inspectAccountRelayImport(
        service: relay,
        pubkey: _pubkey,
        selected: [_existing, 'wss://other.example.com'],
        directories: []);
    expect(report.event, isNull);
    expect(report.responded, ['wss://other.example.com']);
    expect(report.queried, hasLength(2));
  });

  test('normalizes duplicates and does not accept insecure advertised URLs',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final relay = _Relay({
      _existing: [
        _list(1, [
          'wss://RELAY.example.com/',
          _newUrl,
          'ws://unsafe.example.com',
          'wss://127.0.0.1'
        ])
      ]
    }, prefs);
    final report = await inspectAccountRelayImport(
        service: relay,
        pubkey: _pubkey,
        selected: [_existing],
        directories: [_existing]);
    expect(report.queried, [_existing]);
    expect(accountRelayAdditions(report.list!, ['wss://RELAY.example.com/']),
        [_newUrl]);
  });

  testWidgets('no additions still shows timestamp, matches and lookup coverage',
      (tester) async {
    final event = _list(1700000000, [_existing]);
    final report = AccountRelayImportReport(
        event: event,
        list: parseRelayListEvent(event),
        queried: const [_existing],
        responded: const [_existing],
        omitted: 0);
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () =>
                        showAccountRelayImportDialog(context, report, []),
                    child: const Text('Inspect'))))));
    await tester.tap(find.text('Inspect'));
    await tester.pumpAndSettle();
    expect(find.text('1 lookup relays responded.'), findsNothing);
    expect(find.text('1/1 lookup relays responded.'), findsOneWidget);
    expect(find.textContaining('timestamp (UTC)'), findsOneWidget);
    expect(find.textContaining('1 already configured · 0 new'), findsOneWidget);
    expect(find.text('Already configured: $_existing'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Add relays'), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    for (final action in ['approve', 'cancel', 'account changed']) {
      testWidgets('$platform import $action preserves additive persistence',
          (tester) async {
        final prefs = await SharedPreferences.getInstance();
        final relay = _Relay({
          _existing: [
            _list(20, [_existing, _newUrl])
          ]
        }, prefs);
        final identity = _Identity();
        final route = TorProxyService(preferences: prefs);
        var mergeCalls = 0;
        await relay.saveRelays([_existing]);
        await tester.pumpWidget(MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
                body: SettingsPage(
                    preset: MolStrPreset.paper,
                    font: MolStrFont.system,
                    onPresetChanged: (_) async {},
                    onFontChanged: (_) async {},
                    relays: const [_existing],
                    selectedRelays: const [_existing],
                    onAddRelay: (_) async {},
                    onRemoveRelay: (_) async {},
                    onResetRelays: () async {},
                    onMergeRelays: (additions) async {
                      mergeCalls++;
                      final before = relay.loadRelays();
                      final merged = {...before, ...additions}.toList();
                      await relay.saveRelays(merged);
                      return merged.length - before.length;
                    },
                    loadImages: false,
                    onLoadImagesChanged: (_) async {},
                    onOpenTools: null,
                    onOpenDmRelays: null,
                    identityService: identity,
                    relayService: relay,
                    torProxyService: route,
                    preferences: prefs))));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Import account relays'), 500,
            scrollable: find.byType(Scrollable).first);
        await tester.tap(find.text('Import account relays'));
        await tester.pumpAndSettle();
        expect(find.text('Add: $_newUrl'), findsOneWidget);
        expect(mergeCalls, 0);
        expect(relay.loadRelays(), [_existing]);
        if (action == 'account changed') identity.generation++;
        await tester
            .tap(find.text(action == 'cancel' ? 'Cancel' : 'Add relays'));
        await tester.pumpAndSettle();
        final expected =
            action == 'approve' ? [_existing, _newUrl] : [_existing];
        expect(mergeCalls, action == 'approve' ? 1 : 0);
        expect(relay.loadRelays(), expected);
        expect(RelayService(preferences: prefs).loadRelays(), expected);
        expect(relay.publications, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
