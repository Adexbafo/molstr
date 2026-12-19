import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/http_url_policy.dart';
import 'package:molstr/core/updates/manual_update_checker.dart';
import 'package:molstr/features/settings/manual_update_card.dart';

Map<String, Object?> release([String tag = 'v0.1.2+102']) => {
      'tag_name': tag,
      'draft': false,
      'prerelease': false,
      'published_at': '2026-12-01T00:00:00Z',
      'html_url': 'https://github.com/Adexbafo/molstr/releases/tag/$tag',
    };
BoundedHttpResponse response(Object? value, [int status = 200]) =>
    BoundedHttpResponse(
        statusCode: status,
        bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(value))));
void main() {
  test('strict numeric versions and conservative absent build comparison', () {
    int compare(String a, String b) =>
        AppReleaseVersion.parse(a).compareTo(AppReleaseVersion.parse(b));
    expect(compare('v0.1.10', '0.1.9'), greaterThan(0));
    expect(compare('0.1.1+102', '0.1.1+101'), greaterThan(0));
    expect(compare('0.1.1', '0.1.1+101'), 0);
    expect(compare('0.1.1+99', '0.1.1+101'), lessThan(0));
    for (final bad in [
      '1.2',
      '01.2.3',
      '1.2.3-beta',
      '1.2.3+abc',
      '1.2.3/evil',
      ' 1.2.3',
      '1.2.3+9999999999'
    ]) {
      expect(() => AppReleaseVersion.parse(bad), throwsFormatException);
    }
  });
  test('only stable metadata from fixed repository is offered', () {
    final installed = AppReleaseVersion.parse('0.1.1', installedBuild: '101');
    expect(
        ManualUpdateChecker.interpret(response(release()), installed).outcome,
        UpdateOutcome.available);
    expect(
        ManualUpdateChecker.interpret(response(release('v0.1.1')), installed)
            .outcome,
        UpdateOutcome.noNewerRelease);
    expect(
        ManualUpdateChecker.interpret(response(null, 404), installed).outcome,
        UpdateOutcome.noRelease);
    for (final code in [301, 403, 429, 500]) {
      expect(
          () => ManualUpdateChecker.interpret(response(null, code), installed),
          throwsA(isA<UpdateCheckFailure>()));
    }
    for (final overrides in <Map<String, Object?>>[
      {'draft': true},
      {'prerelease': true},
      {'tag_name': 'v1.0.0-beta'},
      {'published_at': null},
      {'published_at': 'bad'},
      {
        'html_url':
            'https://evil.example/Adexbafo/molstr/releases/tag/v0.1.2+102'
      },
      {'html_url': 'https://github.com/Adexbafo/other/releases/tag/v0.1.2+102'},
      {
        'html_url':
            'https://github.com/Adexbafo/molstr/releases/tag/v0.1.2+102?next=evil'
      },
      {
        'html_url':
            'https://github.com/Adexbafo/molstr/releases/tag/v0.1.2+102#evil'
      },
    ]) {
      expect(
          () => ManualUpdateChecker.interpret(
              response({...release(), ...overrides}), installed),
          throwsA(isA<UpdateCheckFailure>()));
    }
    expect(
        () => ManualUpdateChecker.interpret(
            BoundedHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List(ManualUpdateChecker.maxBytes + 1)),
            installed),
        throwsA(isA<UpdateCheckFailure>()));
    expect(
        () => ManualUpdateChecker.interpret(
            response(['not a release']), installed),
        throwsA(isA<UpdateCheckFailure>()));
  });

  test('malformed UTF-8 and deeply nested JSON fail closed', () {
    final installed = AppReleaseVersion.parse('0.1.1');
    for (final bytes in [
      Uint8List.fromList([0xff, 0xfe]),
      Uint8List.fromList(utf8.encode('${'[' * 100}0${']' * 100}')),
      Uint8List.fromList(utf8.encode('{broken')),
    ]) {
      expect(
          () => ManualUpdateChecker.interpret(
              BoundedHttpResponse(statusCode: 200, bodyBytes: bytes),
              installed),
          throwsA(isA<UpdateCheckFailure>()));
    }
  });
  late TorProxyService route;
  late HttpOverrides? previous;
  setUp(() async {
    previous = HttpOverrides.current;
    SharedPreferences.setMockInitialValues({});
    route = TorProxyService(preferences: await SharedPreferences.getInstance())
      ..install();
  });
  tearDown(() {
    HttpOverrides.global = previous;
  });
  test('route changes discard response without fallback or retry', () async {
    final pending = Completer<BoundedHttpResponse>();
    var calls = 0;
    final checker = ManualUpdateChecker(
        routing: route,
        fetch: (uri) {
          calls++;
          expect(uri, ManualUpdateChecker.endpoint);
          return pending.future;
        });
    final result =
        checker.check(installedVersion: '0.1.1', installedBuild: '101');
    final assertion = expectLater(result, throwsA(isA<UpdateCheckFailure>()));
    await route.save(enabled: true, host: '127.0.0.1', port: 9050);
    pending.complete(response(release()));
    await assertion;
    expect(calls, 1);
  });
  test('uninstalled route fails before transport; offline errors remain safe',
      () async {
    var calls = 0;
    final uninstalled =
        TorProxyService(preferences: await SharedPreferences.getInstance());
    await expectLater(
        ManualUpdateChecker(
            routing: uninstalled,
            fetch: (_) async {
              calls++;
              return response(release());
            }).check(installedVersion: '0.1.1'),
        throwsA(isA<UpdateCheckFailure>()));
    expect(calls, 0);
    for (final error in [
      const SocketException('private detail'),
      TimeoutException('private detail'),
      const HandshakeException('private detail')
    ]) {
      try {
        await ManualUpdateChecker(
            routing: route,
            fetch: (_) async => throw error).check(installedVersion: '0.1.1');
        fail('must fail');
      } on UpdateCheckFailure catch (failure) {
        expect(failure.safeMessage, isNot(contains('private detail')));
      }
    }
  });
  testWidgets(
      'manual consent only, cancel is inert, browser needs second confirmation',
      (tester) async {
    var calls = 0, reads = 0, opens = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ManualUpdateCard(
      routing: route,
      checker: ManualUpdateChecker(
          routing: route,
          fetch: (_) async {
            calls++;
            return response(release());
          }),
      readInstalled: () async {
        reads++;
        return const InstalledUpdateVersion('0.1.1', '101');
      },
      openRelease: (uri) async {
        opens++;
        expect(uri.host, 'github.com');
        return true;
      },
    ))));
    expect(calls, 0);
    expect(reads, 0);
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 0);
    expect(reads, 0);
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 1);
    expect(reads, 1);
    expect(opens, 0);
    await tester.tap(find.text('Review release in browser'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opens, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opens, 0);
    await tester.tap(find.text('Review release in browser'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Open browser'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opens, 1);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('routing changed during consent makes no request',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ManualUpdateCard(
      routing: route,
      checker: ManualUpdateChecker(
          routing: route,
          fetch: (_) async {
            calls++;
            return response(release());
          }),
      readInstalled: () async => const InstalledUpdateVersion('0.1.1', '101'),
    ))));
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await route.save(enabled: true, host: '127.0.0.1', port: 9050);
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 0);
    expect(find.textContaining('Routing changed during confirmation'),
        findsOneWidget);
    expect(find.text('Review release in browser'), findsNothing);
  });
  testWidgets('disposed manual check ignores its late result', (tester) async {
    final pending = Completer<BoundedHttpResponse>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ManualUpdateCard(
      routing: route,
      checker:
          ManualUpdateChecker(routing: route, fetch: (_) => pending.future),
      readInstalled: () async => const InstalledUpdateVersion('0.1.1', '101'),
    ))));
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(response(release()));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  for (final code in [404, 429, 500]) {
    testWidgets('HTTP $code is visible without offering a browser update',
        (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ManualUpdateCard(
        routing: route,
        checker: ManualUpdateChecker(
            routing: route,
            fetch: (_) async {
              calls++;
              return response(null, code);
            }),
        readInstalled: () async => const InstalledUpdateVersion('0.1.1', '101'),
      ))));
      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Check now'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls, 1);
      expect(find.text('Review release in browser'), findsNothing);
      expect(
          find.textContaining(code == 404
              ? 'No public stable release'
              : code == 429
                  ? 'rate-limited'
                  : 'usable update information'),
          findsOneWidget);
    });
  }
}
