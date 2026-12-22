import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/unread_inbox.dart';
import 'package:molstr/features/notifications/notifications_page.dart';

final _me = NostrEvent.sign(
        privateKeyHex: '1' * 64, kind: 1, content: '', createdAt: 1700000000)
    .pubkey;
final _other = NostrEvent.sign(
        privateKeyHex: '3' * 64, kind: 1, content: '', createdAt: 1700000000)
    .pubkey;
NostrEvent _mention(int i, {String? viewer}) => NostrEvent.sign(
    privateKeyHex: '2' * 64,
    kind: 1,
    content: 'Disposable notification $i',
    tags: [
      ['p', viewer ?? _me]
    ],
    createdAt: 1700000000 + i);

const _empty = RelayQueryResult(events: [], respondingRelays: 1);
const _unavailable = RelayQueryResult(events: [], respondingRelays: 0);

class _QueryRelay extends RelayService {
  final requests = <Completer<RelayQueryResult>>[];
  bool throwMetadata = false;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) {
    if ((filter['kinds'] as List).contains(0)) {
      if (throwMetadata) {
        return Future.error(StateError('Fixture profiles unavailable'));
      }
      return Future.value(_empty);
    }
    final result = Completer<RelayQueryResult>();
    requests.add(result);
    return result.future;
  }
}

// Real local WebSocket + canonical LiveSubscription verification; no public
// relays, native keyring, signer prompts, or production credentials.
class _LiveSource {
  _LiveSource(this.server);
  final HttpServer server;
  (WebSocket, String)? subscription;
  final sockets = <WebSocket>[];
  String get url => 'ws://127.0.0.1:${server.port}';

  static Future<_LiveSource> start() async {
    final source =
        _LiveSource(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    source.server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      source.sockets.add(socket);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as List;
        if (frame[0] == 'REQ' && source.subscription == null) {
          source.subscription = (socket, frame[1] as String);
        }
      }, onError: (_) {});
    });
    return source;
  }

  Future<void> send(WidgetTester tester, List<NostrEvent> events,
      {int unreadDelta = 1}) async {
    await _until(tester, () => subscription != null);
    final (socket, subId) = subscription!;
    final inbox = UnreadInbox.instance;
    final expected = inbox.notifications(_me) + unreadDelta;
    for (final event in events) {
      socket.add(jsonEncode(['EVENT', subId, event.toJson()]));
    }
    await _until(tester, () => inbox.notifications(_me) >= expected);
  }

  Future<void> close() async {
    for (final socket in sockets) {
      unawaited(socket.close());
    }
    await server.close(force: true);
  }
}

// Drive both the widget fake zone and real socket/isolate work. Wait on actual
// REQ/unread delivery, never assume a fixed delay means verification finished.
Future<void> _until(WidgetTester tester, bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > const Duration(seconds: 8)) {
      throw TimeoutException('Local relay delivery did not complete');
    }
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
}

Future<_LiveSource> _start(WidgetTester tester) async {
  late _LiveSource source;
  await tester.runAsync(() async => source = await _LiveSource.start());
  addTearDown(() => tester.runAsync(source.close));
  return source;
}

Future<void> _show(WidgetTester tester, _QueryRelay query, _LiveSource source,
    {String? pubkey, bool active = true}) async {
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: NotificationsPage(
              active: active,
              relayService: query,
              relays: [source.url],
              pubkey: pubkey ?? _me,
              loadImages: false))));
  await tester.pump();
}

Finder get _mentions =>
    find.textContaining('mentioned you', findRichText: true);
Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  // Dart's WebSocket close handshake has a five-second fallback timer.
  // Drain that transport cleanup after the page has cancelled its own timers.
  await tester.pump(const Duration(seconds: 6));
}

void main() {
  setUp(() {
    UnreadInbox.instance.reset();
    UnreadInbox.instance.activeDestination = 0;
  });

  testWidgets(
      'hidden history waits for tab selection, then loads without Refresh',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source, active: false);
    expect(query.requests, isEmpty);
    await _show(tester, query, source, active: true);
    expect(query.requests, hasLength(1));
    query.requests.single
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(query.requests, hasLength(1));
    await _dispose(tester);
  });

  testWidgets(
      'hidden live activity stays subscribed without background history',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source, active: false);
    await source.send(tester, [_mention(1)]);
    await tester.pump(const Duration(seconds: 3));
    expect(query.requests, isEmpty);
    expect(UnreadInbox.instance.notifications(_me), 1);
    await _show(tester, query, source, active: true);
    expect(query.requests, hasLength(1));
    query.requests.single.complete(_empty);
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    await _dispose(tester);
  });

  testWidgets(
      'reentering after failed history reads once without manual Refresh',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    try {
      query.requests.single.complete(_unavailable);
      await tester.pumpAndSettle();
      expect(find.text('No relay responded.'), findsOneWidget);
      // Failure alone must not start an automatic retry loop.
      await tester.pump(const Duration(seconds: 30));
      expect(query.requests, hasLength(1));
      await _show(tester, query, source, active: false);
      await _show(tester, query, source, active: true);
      expect(query.requests, hasLength(2));
      query.requests.last.complete(
          RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
      await tester.pumpAndSettle();
      expect(_mentions, findsOneWidget);
      expect(query.requests, hasLength(2));
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('returning while history is pending does not duplicate the query',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    await _show(tester, query, source, active: false);
    await _show(tester, query, source, active: true);
    expect(query.requests, hasLength(1));
    query.requests.single
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(query.requests, hasLength(1));
    await _dispose(tester);
  });

  testWidgets('initial history appears without Refresh or a live alert',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    expect(query.requests, hasLength(1));
    // Historical activity is outside the short live window. A cold initial
    // query, not another live event or user action, must populate the list.
    await tester.pump(const Duration(seconds: 3));
    query.requests.single
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(query.requests, hasLength(1));
    expect(UnreadInbox.instance.notifications(_me), 0);
    expect(find.text('No relay responded.'), findsNothing);
    await _dispose(tester);
  });

  testWidgets('live activity recovers failed initial history without Refresh',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    query.requests.single.complete(_unavailable);
    await tester.pumpAndSettle();
    expect(find.text('No relay responded.'), findsOneWidget);
    await source.send(tester, [_mention(1)]);
    await tester.pump();
    expect(_mentions, findsOneWidget);
    expect(find.text('No relay responded.'), findsNothing);
    expect(query.requests, hasLength(1), reason: 'no manual Load or refresh');
    await _dispose(tester);
  });

  testWidgets('live alert has a visible event before pending history completes',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    try {
      expect(query.requests, hasLength(1));
      await source.send(tester, [_mention(1)]);
      await tester.pump();
      expect(_mentions, findsOneWidget);
      // An older, empty query must not erase what triggered the alert.
      query.requests.single.complete(_empty);
      await tester.pumpAndSettle();
      expect(_mentions, findsOneWidget);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('failed and throwing reloads retain received activity',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    await source.send(tester, [_mention(1)]);
    query.requests.single.complete(_unavailable);
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(find.text('No relay responded.'), findsNothing);
    expect(find.text('Refresh failed. Showing previously received activity.'),
        findsOneWidget);
    await tester.tap(find.text('Load'));
    await tester.pump();
    query.requests.last.completeError(StateError('Fixture unavailable'));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(find.text('Load'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _dispose(tester);
  });

  testWidgets('live burst coalesces behind history instead of obsoleting it',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    await source.send(tester, [_mention(1)]);
    await tester.pump(const Duration(seconds: 2));
    expect(query.requests, hasLength(1));
    query.requests.single.complete(_empty);
    await tester.pump();
    expect(query.requests, hasLength(2));
    query.requests.last.complete(_empty);
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(find.text('Load'), findsOneWidget);
    await _dispose(tester);
  });

  testWidgets('continuous activity does not postpone reload indefinitely',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    query.requests.single.complete(_empty);
    await tester.pumpAndSettle();
    await source.send(tester, [_mention(1)]);
    await tester.pump(const Duration(seconds: 1));
    await source.send(tester, [_mention(2)]);
    await tester.pump(const Duration(seconds: 1));
    expect(query.requests, hasLength(2));
    query.requests.last.complete(_empty);
    await tester.pumpAndSettle();
    expect(_mentions, findsNWidgets(2));
    await _dispose(tester);
  });

  testWidgets('same-element account change fences old history results',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    await _show(tester, query, source, pubkey: _other);
    expect(query.requests, hasLength(2));
    query.requests.first
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pump();
    expect(_mentions, findsNothing);
    query.requests.last.complete(_empty);
    await tester.pumpAndSettle();
    expect(find.text('No notifications yet'), findsOneWidget);
    await _dispose(tester);
  });

  testWidgets('unsolicited other-account live events are not displayed',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    query.requests.single.complete(_empty);
    await tester.pumpAndSettle();
    // The authentic but unrelated first event must not enter the list/unread.
    await source.send(tester, [
      _mention(1, viewer: _other),
      _mention(2),
    ]);
    await tester.pump();
    expect(_mentions, findsOneWidget);
    expect(UnreadInbox.instance.notifications(_me), 1);
    await _dispose(tester);
  });

  testWidgets('empty failed history unlocks Load and can recover',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay();
    await _show(tester, query, source);
    query.requests.single
        .completeError(StateError('Fixture history unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('No relay responded.'), findsOneWidget);
    await tester.tap(find.text('Load'));
    await tester.pump();
    query.requests.last
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(find.text('No relay responded.'), findsNothing);
    expect(tester.takeException(), isNull);
    await _dispose(tester);
  });

  testWidgets('profile failure never hides already loaded activity',
      (tester) async {
    final source = await _start(tester);
    final query = _QueryRelay()..throwMetadata = true;
    await _show(tester, query, source);
    query.requests.single
        .complete(RelayQueryResult(events: [_mention(1)], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(_mentions, findsOneWidget);
    expect(find.text('No relay responded.'), findsNothing);
    expect(find.text('Load'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _dispose(tester);
  });
}
