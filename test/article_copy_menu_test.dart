import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/ui/render/article_card.dart';

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Copying must not make requests');
  }
}

ArticleData _article({String d = 'relay guide 🔒'}) =>
    ArticleData.fromEvent(NostrEvent.sign(
        privateKeyHex: '1a' * 32,
        kind: 30023,
        createdAt: 1700000000,
        content: 'Public readable text.',
        tags: [
          ['d', d],
          ['title', 'Copyable article']
        ]))!;

Future<void> _show(WidgetTester tester, ArticleData article, bool detail) =>
    tester.pumpWidget(MaterialApp(
        home: detail
            ? ArticleDetailPage(article: article)
            : Scaffold(
                body: ArticleCard(
                    article: article,
                    profile: null,
                    provenance: '',
                    loadImages: false))));

void main() {
  for (final detail in [false, true]) {
    testWidgets(
        'public article copy actions work on ${detail ? 'reader' : 'card'}',
        (tester) async {
      final copied = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final previous = HttpOverrides.current;
      final network = _NoNetwork();
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = previous);
      final article = _article();
      await _show(tester, article, detail);
      await tester.pumpAndSettle();
      expect(copied, isEmpty);
      final naddr = Nip19.naddrFromCoordinate(
          pubkeyHex: article.event.pubkey,
          kind: 30023,
          identifier: article.event.dTag);
      final actions = {
        'Copy article ID (naddr)': naddr,
        'Copy article link': 'https://njump.me/$naddr',
        'Copy event ID (note1…)': Nip19.encodeKey('note', article.event.id),
      };
      for (final action in actions.entries) {
        await tester.tap(find.byTooltip('Copy article reference'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action.key));
        await tester.pumpAndSettle();
        expect(copied.last, action.value);
        if (!detail) expect(find.byType(ArticleDetailPage), findsNothing);
      }
      expect(copied.length, 3);
      expect(network.calls, 0);
      if (!detail) {
        await tester.tap(find.text('Copyable article'));
        await tester.pumpAndSettle();
        expect(find.byType(ArticleDetailPage), findsOneWidget);
        expect(find.byTooltip('Copy article reference'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
        variant: TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.linux}));
  }

  testWidgets(
      'oversized identifier disables naddr but exact event link remains copyable',
      (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final article = _article(d: 'é' * 128);
    await _show(tester, article, true);
    await tester.tap(find.byTooltip('Copy article reference'));
    await tester.pumpAndSettle();
    final item = tester.widget<PopupMenuItem<String>>(find.ancestor(
        of: find.text('Copy article ID (naddr)'),
        matching: find.byType(PopupMenuItem<String>)));
    expect(item.enabled, isFalse);
    await tester.tap(find.text('Copy article link'));
    await tester.pumpAndSettle();
    expect(copied,
        'https://njump.me/${Nip19.encodeKey('note', article.event.id)}');
    expect(tester.takeException(), isNull);
  });

  testWidgets('clipboard failure shows a static message, not exception details',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(
            code: 'denied', message: 'private error details');
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await _show(tester, _article(), true);
    await tester.tap(find.byTooltip('Copy article reference'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy article link'));
    await tester.pumpAndSettle();
    expect(find.text('Could not copy the article reference.'), findsOneWidget);
    expect(find.textContaining('private error'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
