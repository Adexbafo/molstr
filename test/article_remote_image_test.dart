import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/http_url_policy.dart';
import 'package:molstr/ui/render/article_remote_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');

Future<void> _show(
  WidgetTester tester, {
  String url = 'https://example.com/photo.png',
  required Future<BoundedHttpResponse> Function(Uri) fetch,
}) =>
    tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ArticleRemoteImage(url: url, alt: 'Photo', fetch: fetch))));

void main() {
  testWidgets('late installed route is listened to after explicit image tap',
      (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    await _show(tester,
        fetch: (_) async =>
            BoundedHttpResponse(statusCode: 200, bodyBytes: _png));
    SharedPreferences.setMockInitialValues({});
    final route =
        TorProxyService(preferences: await SharedPreferences.getInstance())
          ..install();
    await tester.tap(find.text('Tap to load image'));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    await route.save(enabled: true, host: '127.0.0.1', port: 9050);
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(find.text('Tap to load image'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('no request before tap; raster stays in memory after consent',
      (tester) async {
    var calls = 0;
    await _show(tester, fetch: (uri) async {
      calls++;
      expect(uri.toString(), 'https://example.com/photo.png');
      return BoundedHttpResponse(statusCode: 200, bodyBytes: _png);
    });
    expect(calls, 0);
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.text('Tap to load image'));
    await tester.pump();
    expect(calls, 1);
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<ResizeImage>());
    expect((image.image as ResizeImage).imageProvider, isA<MemoryImage>());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('unsafe targets cannot be tapped or fetched', (tester) async {
    var calls = 0;
    for (final url in [
      'http://example.com/x',
      'https://127.0.0.1/x',
      'https://intranet.local/x',
      'data:image/png;base64,x',
      'javascript:alert(1)',
      'https://user:secret@example.com/x'
    ]) {
      await _show(tester, url: url, fetch: (_) async {
        calls++;
        throw StateError('must not fetch');
      });
      expect(find.text('Tap to load image'), findsNothing);
    }
    expect(calls, 0);
  });

  testWidgets('rejects scripts, SVG, redirects, oversized bytes and errors',
      (tester) async {
    for (final response in [
      BoundedHttpResponse(
          statusCode: 200,
          bodyBytes: Uint8List.fromList('<svg onload="steal()"/>'.codeUnits)),
      BoundedHttpResponse(
          statusCode: 200,
          bodyBytes: Uint8List.fromList('<html>Bad</html>'.codeUnits)),
      BoundedHttpResponse(statusCode: 302, bodyBytes: _png),
      BoundedHttpResponse(statusCode: 404, bodyBytes: _png),
      BoundedHttpResponse(
          statusCode: 200,
          bodyBytes: Uint8List(ArticleRemoteImage.maxBytes + 1)),
    ]) {
      await _show(tester, fetch: (_) async => response);
      await tester.tap(find.text('Tap to load image'));
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(find.text('Image could not load safely. Tap to retry.'),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('replacement URL revokes consent and discards late response',
      (tester) async {
    final pending = Completer<BoundedHttpResponse>();
    var calls = 0;
    Future<BoundedHttpResponse> fetch(Uri _) {
      calls++;
      return pending.future;
    }

    await _show(tester, fetch: fetch);
    await tester.tap(find.text('Tap to load image'));
    await tester.pump();
    await _show(tester, url: 'https://example.com/new.png', fetch: fetch);
    pending.complete(BoundedHttpResponse(statusCode: 200, bodyBytes: _png));
    await tester.pump();
    expect(calls, 1);
    expect(find.byType(Image), findsNothing);
    expect(find.text('Tap to load image'), findsOneWidget);
  });

  testWidgets(
      'routing change discards an in-flight response and requires new tap',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final previous = HttpOverrides.current;
    final route = TorProxyService(preferences: prefs)..install();
    addTearDown(() => HttpOverrides.global = previous);
    final pending = Completer<BoundedHttpResponse>();
    await _show(tester, fetch: (_) => pending.future);
    await tester.tap(find.text('Tap to load image'));
    await tester.pump();
    await route.save(enabled: true, host: '127.0.0.1', port: 9050);
    pending.complete(BoundedHttpResponse(statusCode: 200, bodyBytes: _png));
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(find.text('Tap to load image'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
