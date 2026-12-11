import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_acquisition.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';

class _TestOp implements ZapProviderLookupOperation {
  _TestOp({this.cooperative = true});

  final bool cooperative;
  final Completer<ZapProviderLookupResponse> completer =
      Completer<ZapProviderLookupResponse>();
  bool cancelled = false;

  @override
  Future<ZapProviderLookupResponse> get result => completer.future;

  @override
  void cancel() {
    cancelled = true;
    if (cooperative && !completer.isCompleted) {
      completer.completeError(const SocketException('cancelled'));
    }
  }
}

class _TestTransport implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  _TestTransport({this.cooperativeCallback = true});

  final bool cooperativeCallback;
  final List<Uri> discoveryUrls = [];
  final List<(Uri, int, String)> callbacks = [];
  final List<_TestOp> discoveryOps = [];
  final List<_TestOp> callbackOps = [];

  @override
  ZapProviderLookupOperation start(Uri url) {
    discoveryUrls.add(url);
    final op = _TestOp();
    discoveryOps.add(op);
    return op;
  }

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) {
    callbacks.add((callback, amountMsats, requestJson));
    final op = _TestOp(cooperative: cooperativeCallback);
    callbackOps.add(op);
    return op;
  }
}

void main() {
  const dir = 'test/fixtures/zap_validation';
  final note = NostrEvent.fromJsonVerified(
    jsonDecode(File('$dir/target.json').readAsStringSync())
        as Map<String, dynamic>,
  )!;
  final request = NostrEvent.fromJsonVerified(
    jsonDecode(File('$dir/request.json').readAsStringSync())
        as Map<String, dynamic>,
  )!;
  final invoice = File('$dir/invoice.txt').readAsStringSync().trim();
  final baseNow = DateTime.fromMillisecondsSinceEpoch(
    1700000100 * 1000,
    isUtc: true,
  );
  final profile = NostrEvent.sign(
    privateKeyHex: '11' * 32,
    kind: 0,
    createdAt: 1700000001,
    content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
  );

  String discoveryBody({
    String callback = 'https://callback.example.net/lnurlp/alice/pay?k=v',
    int minMsats = 1000,
    int maxMsats = 1000000,
  }) =>
      jsonEncode({
        'callback': callback,
        'minSendable': minMsats,
        'maxSendable': maxMsats,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': 'ab' * 32,
      });

  test(
    'acquires validated cross-host invoice and rechecks freshness synchronously',
    () async {
      final transport = _TestTransport();
      var generation = 0;
      var now = baseNow;
      var tick = Duration.zero;
      final resolver = ZapProviderResolver(
        lookup: transport,
        routingGeneration: () => generation,
        clock: () => now,
        monotonicClock: () => tick,
        successTtl: const Duration(minutes: 5),
      );

      final future = acquireOutgoingZapInvoice(
        target: note,
        recipientProfile: profile,
        zapRequest: request,
        expectedSenderPubkey: request.pubkey,
        expectedMsats: 21000,
        expectedNetwork: ZapInvoiceNetwork.bitcoin,
        resolver: resolver,
        callbackLookup: transport,
        routingGeneration: () => generation,
        isStillCurrent: () => true,
        clock: () => now,
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        transport.discoveryUrls.single.toString(),
        'https://zaptest.example.org/.well-known/lnurlp/alice',
      );
      transport.discoveryOps.single.completer.complete(
        ZapProviderLookupResponse(statusCode: 200, body: discoveryBody()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.callbacks, hasLength(1));
      final (cbUri, sentAmount, sentRequest) = transport.callbacks.single;
      expect(
        cbUri.toString(),
        'https://callback.example.net/lnurlp/alice/pay?k=v',
      );
      expect(sentAmount, 21000);
      expect(sentRequest, jsonEncode(request.toJson()));

      transport.callbackOps.single.completer.complete(
        ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({'status': 'OK', 'pr': invoice}),
        ),
      );
      final prepared = await future;
      expect(prepared, isNotNull);
      expect(prepared!.invoice, invoice);
      expect(
        prepared.isStillValid(
          target: note,
          recipientProfile: profile,
          zapRequest: request,
          resolver: resolver,
          currentRoutingGeneration: generation,
          isCallerCurrent: true,
          now: now,
        ),
        isTrue,
      );

      // Routing change, caller invalidation, or resolver TTL expiry invalidates.
      expect(
        prepared.isStillValid(
          target: note,
          recipientProfile: profile,
          zapRequest: request,
          resolver: resolver,
          currentRoutingGeneration: generation + 1,
          isCallerCurrent: true,
          now: now,
        ),
        isFalse,
      );
      tick += const Duration(minutes: 6);
      expect(
        prepared.isStillValid(
          target: note,
          recipientProfile: profile,
          zapRequest: request,
          resolver: resolver,
          currentRoutingGeneration: generation,
          isCallerCurrent: true,
          now: now,
        ),
        isFalse,
      );
    },
  );

  test(
    'amount outside provider limits stops before invoking invoice callback',
    () async {
      final transport = _TestTransport();
      final resolver = ZapProviderResolver(
        lookup: transport,
        routingGeneration: () => 0,
        clock: () => baseNow,
      );
      final future = acquireOutgoingZapInvoice(
        target: note,
        recipientProfile: profile,
        zapRequest: request,
        expectedSenderPubkey: request.pubkey,
        expectedMsats: 21000,
        expectedNetwork: ZapInvoiceNetwork.bitcoin,
        resolver: resolver,
        callbackLookup: transport,
        routingGeneration: () => 0,
        isStillCurrent: () => true,
        clock: () => baseNow,
      );
      await Future<void>.delayed(Duration.zero);
      transport.discoveryOps.single.completer.complete(
        ZapProviderLookupResponse(
          statusCode: 200,
          body: discoveryBody(minMsats: 50000, maxMsats: 100000),
        ),
      );
      expect(await future, isNull);
      expect(transport.callbacks, isEmpty);
    },
  );

  test(
    'control cancels callback immediately, cannot be reused, and waits for settlement',
    () async {
      final transport = _TestTransport(cooperativeCallback: false);
      final resolver = ZapProviderResolver(
        lookup: transport,
        routingGeneration: () => 0,
        clock: () => baseNow,
      );
      final control = ZapOutgoingAcquisitionControl();
      final future = acquireOutgoingZapInvoice(
        target: note,
        recipientProfile: profile,
        zapRequest: request,
        expectedSenderPubkey: request.pubkey,
        expectedMsats: 21000,
        expectedNetwork: ZapInvoiceNetwork.bitcoin,
        resolver: resolver,
        callbackLookup: transport,
        routingGeneration: () => 0,
        isStillCurrent: () => true,
        clock: () => baseNow,
        control: control,
      );
      // Reusing the same control must fail closed immediately.
      expect(
        await acquireOutgoingZapInvoice(
          target: note,
          recipientProfile: profile,
          zapRequest: request,
          expectedSenderPubkey: request.pubkey,
          expectedMsats: 21000,
          expectedNetwork: ZapInvoiceNetwork.bitcoin,
          resolver: resolver,
          callbackLookup: transport,
          routingGeneration: () => 0,
          isStillCurrent: () => true,
          clock: () => baseNow,
          control: control,
        ),
        isNull,
      );
      await Future<void>.delayed(Duration.zero);
      transport.discoveryOps.single.completer.complete(
        ZapProviderLookupResponse(statusCode: 200, body: discoveryBody()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.callbackOps, hasLength(1));

      var settled = false;
      unawaited(control.settled.then((_) => settled = true));
      control.cancel();
      expect(await future, isNull);
      expect(transport.callbackOps.single.cancelled, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(settled, isFalse);

      transport.callbackOps.single.completer.completeError(
        StateError('late failure'),
      );
      await control.settled.timeout(const Duration(seconds: 2));
      expect(settled, isTrue);
    },
  );
}
