import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';

void main() {
  final requestId = 'aa' * 32;
  final preimage = '55' * 32;
  final paymentHash = sha256.convert(List<int>.filled(32, 0x55)).toString();

  NwcResponse response({
    String? id,
    bool success = true,
    String resultType = 'pay_invoice',
    Map<String, dynamic>? result,
    String? errorCode,
    String? errorMessage,
  }) =>
      NwcResponse(
        requestId: id ?? requestId,
        success: success,
        resultType: resultType,
        result: result ?? {'preimage': preimage},
        errorCode: errorCode,
        errorMessage: errorMessage,
      );

  ZapNwcResponseObservation inspect(NwcResponse? value,
          {String? expectedId, String? hash}) =>
      inspectZapNwcResponse(
        response: value,
        expectedRequestId: expectedId ?? requestId,
        expectedPaymentHash: hash ?? paymentHash,
      );

  test('matches the expected preimage without returning it', () {
    expect(inspect(response()), ZapNwcResponseObservation.matchingPreimage);
    expect(
        inspect(
            response(
                id: requestId.toUpperCase(),
                result: {'preimage': preimage.toUpperCase()}),
            expectedId: requestId.toUpperCase(),
            hash: paymentHash.toUpperCase()),
        ZapNwcResponseObservation.matchingPreimage);
  });

  test('null, errors, wrong method and wrong request remain unknown', () {
    for (final item in [
      null,
      response(success: false),
      response(errorCode: 'error'),
      response(errorMessage: 'error'),
      response(resultType: 'get_info'),
      response(id: 'bb' * 32),
      response(id: 'not-a-request'),
    ]) {
      expect(inspect(item), ZapNwcResponseObservation.unknown);
    }
    expect(inspect(response(), expectedId: 'short'),
        ZapNwcResponseObservation.unknown);
    expect(
        inspect(response(), hash: 'short'), ZapNwcResponseObservation.unknown);
    expect(inspect(response(), hash: '00' * 32),
        ZapNwcResponseObservation.unknown);
  });

  test('missing, malformed, enormous or wrong preimage remain unknown', () {
    for (final item in [
      <String, dynamic>{},
      {'preimage': null},
      {'preimage': 123},
      {'preimage': ''},
      {'preimage': 'x' * 64},
      {'preimage': '55' * 31},
      {'preimage': '55' * 33},
      {'preimage': '55' * 100000},
      {'preimage': '44' * 32},
    ]) {
      expect(
          inspect(response(result: item)), ZapNwcResponseObservation.unknown);
    }
  });
}
