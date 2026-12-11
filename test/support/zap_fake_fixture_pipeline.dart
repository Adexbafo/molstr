import 'dart:convert';

import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/lnurl.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_inspection.dart';
import 'package:molstr/core/payments/zap_outgoing_request_inspection.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';

import 'zap_fake_async_coordinator.dart';

/// Local test adapter only. Provider responses and wallet stages are fake.
/// This does not authenticate a provider, callback, payee or wallet and must
/// never be imported by production code or used as payment authorization.
class FakeFixturePipeline {
  FakeFixturePipeline({
    required this.target,
    required this.profile,
    required this.request,
    required this.expectedSender,
    required this.invoice,
    required this.requestTime,
    required this.invoiceTime,
    this.providerStatus = 200,
    this.invoiceStatus = 200,
    this.amountMsats = 21000,
    this.network = ZapInvoiceNetwork.bitcoin,
    String? providerBody,
    this.sentRequestOverride,
    this.onProviderResponse,
    this.beforePublication,
    FakeZapOperations? fakeOperations,
  })  : operations = fakeOperations ?? FakeZapOperations(),
        providerBody = providerBody ??
            jsonEncode({
              'callback': 'https://zaptest.example.org/callback',
              'minSendable': 1000,
              'maxSendable': 1000000,
              'metadata': '[]',
              'allowsNostr': true,
              'nostrPubkey': 'ab' * 32,
            }) {
    operations.gates[FakeZapStep.inspect] = _ScriptedGate(_inspectRequest);
    operations.gates[FakeZapStep.provider] = _ScriptedGate(_providerResponse);
    operations.gates[FakeZapStep.invoice] = _ScriptedGate(_callbackResponse);
    operations.gates[FakeZapStep.verifyInvoice] =
        _ScriptedGate(_inspectInvoice);
    for (final step in [
      FakeZapStep.reserve,
      FakeZapStep.connect,
      FakeZapStep.mark
    ]) {
      operations.gates[step] = _ScriptedGate(() => true);
    }
    // The wallet is not simulated here. This is always an unknown response;
    // no preimage, NWC signature, wallet or settlement is checked.
    operations.gates[FakeZapStep.response] = _ScriptedGate(() => false);
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => revision,
      clock: () => monotonicTime,
      initialRevision: revision,
      deadline: 200,
      beforePublication: beforePublication,
      finalSafetyCheck: _checkFreshAtBoundary,
    );
  }

  final NostrEvent target;
  final NostrEvent profile;
  final NostrEvent request;
  final String expectedSender;
  final String invoice;
  final DateTime requestTime;
  DateTime invoiceTime;
  final int providerStatus;
  final int invoiceStatus;
  final int amountMsats;
  final ZapInvoiceNetwork network;
  final String providerBody;
  final String? sentRequestOverride;
  final void Function()? onProviderResponse;
  final void Function()? beforePublication;
  final FakeZapOperations operations;
  late final FakeAsyncZapCoordinator coordinator;
  int revision = 7;
  int monotonicTime = 100;
  OutgoingZapRequestInspection? requestInspection;
  OutgoingZapInvoiceInspection? invoiceInspection;
  LnurlPayParams? _params;
  String? sentRequestJson;
  String? _returnedInvoice;

  // Test-only observations, not payment authorization.
  int boundaryChecks = 0;
  bool? invoiceFreshAtBoundary;
  bool? requestFreshAtBoundary;

  bool _inspectRequest() {
    requestInspection = inspectOutgoingZapRequest(
      target: target,
      recipientProfile: profile,
      zapRequest: request,
      expectedSenderPubkey: expectedSender,
      expectedMsats: amountMsats,
      now: requestTime,
    );
    return requestInspection != null;
  }

  bool _providerResponse() {
    try {
      final inspected = requestInspection;
      if (inspected == null ||
          providerStatus != 200 ||
          utf8.encode(providerBody).length > 16384) {
        return false;
      }
      final decoded = jsonDecode(providerBody);
      if (decoded is! Map<String, dynamic> ||
          decoded['minSendable'] is! int ||
          decoded['maxSendable'] is! int ||
          decoded['allowsNostr'] != true ||
          decoded['nostrPubkey'] is! String ||
          !RegExp(r'^[a-fA-F0-9]{64}$')
              .hasMatch(decoded['nostrPubkey'] as String)) {
        return false;
      }
      final params = LnurlPayParams.fromJson(decoded);
      validateAmountMsats(inspected.amountMsats, params);
      final callback = Uri.parse(params.callback);
      // Test-only conservative same-origin policy, not a product decision.
      if (callback.scheme != inspected.providerUri.scheme ||
          callback.host != inspected.providerUri.host ||
          callback.port != inspected.providerUri.port) {
        return false;
      }
      // Check URL shape using the existing builder; this does not connect or
      // validate DNS/IP/TLS. No real callback traffic occurs in this harness.
      buildZapInvoiceCallbackUri(
          callback: callback,
          amountMsats: inspected.amountMsats,
          requestJson: inspected.exactRequestJson);
      _params = params;
      onProviderResponse?.call();
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _callbackResponse() {
    try {
      final inspected = requestInspection;
      final params = _params;
      if (inspected == null || params == null || invoiceStatus != 200) {
        return false;
      }
      final uri = buildZapInvoiceCallbackUri(
        callback: Uri.parse(params.callback),
        amountMsats: inspected.amountMsats,
        requestJson: sentRequestOverride ?? inspected.exactRequestJson,
      );
      sentRequestJson = uri.queryParameters['nostr'];
      // Fake response data, not a network request or authenticated response.
      final body = jsonEncode({'pr': invoice});
      if (utf8.encode(body).length > 16384) return false;
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic> || decoded['pr'] is! String) {
        return false;
      }
      _returnedInvoice = decoded['pr'] as String;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Test-only access for a loopback transport experiment. This callback does
  /// not authenticate a payee or implement a production freshness policy.
  bool recheckForLoopbackTest() => _checkFreshAtBoundary();

  /// Rechecks the actual fixture evidence against the test clock immediately
  /// before the simulated counter. Neither this synchronous test hook nor the
  /// fake clock is a real lifecycle, routing or NWC publication fence.
  bool _checkFreshAtBoundary() {
    boundaryChecks++;
    final originalRequest = requestInspection;
    final originalInvoice = invoiceInspection;
    final sent = sentRequestJson;
    final returned = _returnedInvoice;
    final now = invoiceTime;
    if (originalRequest == null ||
        originalInvoice == null ||
        sent == null ||
        returned == null ||
        sent != originalRequest.exactRequestJson ||
        now.isBefore(requestTime) ||
        now.isBefore(originalInvoice.checkedAt)) {
      return false;
    }
    final freshInvoice = inspectOutgoingZapInvoice(
      invoice: returned,
      expectedMsats: originalRequest.amountMsats,
      requestJson: sent,
      expectedNetwork: network,
      now: now,
    );
    invoiceFreshAtBoundary = freshInvoice != null &&
        freshInvoice.paymentHash == originalInvoice.paymentHash &&
        freshInvoice.network == originalInvoice.network;
    if (invoiceFreshAtBoundary != true) return false;
    final freshRequest = inspectOutgoingZapRequest(
      target: target,
      recipientProfile: profile,
      zapRequest: request,
      expectedSenderPubkey: expectedSender,
      expectedMsats: amountMsats,
      now: now,
    );
    requestFreshAtBoundary = freshRequest != null &&
        freshRequest.targetId == originalRequest.targetId &&
        freshRequest.recipientPubkey == originalRequest.recipientPubkey &&
        freshRequest.profileId == originalRequest.profileId &&
        freshRequest.senderPubkey == originalRequest.senderPubkey &&
        freshRequest.requestId == originalRequest.requestId &&
        freshRequest.amountMsats == originalRequest.amountMsats &&
        freshRequest.providerUri == originalRequest.providerUri &&
        freshRequest.exactRequestJson == originalRequest.exactRequestJson;
    return requestFreshAtBoundary == true;
  }

  bool _inspectInvoice() {
    final requestEvidence = requestInspection;
    final sent = sentRequestJson;
    final returned = _returnedInvoice;
    if (requestEvidence == null ||
        sent == null ||
        returned == null ||
        sent != requestEvidence.exactRequestJson) {
      return false;
    }
    invoiceInspection = inspectOutgoingZapInvoice(
      invoice: returned,
      expectedMsats: requestEvidence.amountMsats,
      requestJson: sent,
      expectedNetwork: network,
      now: invoiceTime,
    );
    return invoiceInspection != null;
  }
}

class _ScriptedGate extends FakeZapGate {
  _ScriptedGate(this.evaluate);
  final bool Function() evaluate;

  @override
  Future<bool> start() {
    final future = super.start();
    try {
      result.complete(evaluate());
    } catch (_) {
      result.complete(false);
    }
    return future;
  }
}
