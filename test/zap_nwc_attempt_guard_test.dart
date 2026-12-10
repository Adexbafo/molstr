import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_guard.dart';

void main() {
  final hash = 'ab' * 32;
  const bitcoin = ZapInvoiceNetwork.bitcoin;
  test('reserves once, normalizes case, and distinguishes networks', () {
    final guard = ZapNwcAttemptGuard();
    expect(guard.reserve(network: bitcoin, paymentHash: hash),
        ZapNwcAttemptReservation.reserved);
    expect(guard.reserve(network: bitcoin, paymentHash: hash.toUpperCase()),
        ZapNwcAttemptReservation.duplicate);
    expect(guard.reserve(network: ZapInvoiceNetwork.testnet, paymentHash: hash),
        ZapNwcAttemptReservation.reserved);
  });

  test('concurrent requests in this isolate yield one reservation', () async {
    final guard = ZapNwcAttemptGuard();
    final results = await Future.wait(List.generate(
        50,
        (_) =>
            Future(() => guard.reserve(network: bitcoin, paymentHash: hash))));
    expect(
        results.where((x) => x == ZapNwcAttemptReservation.reserved).length, 1);
    expect(results.where((x) => x == ZapNwcAttemptReservation.duplicate).length,
        49);
  });

  test('rejects malformed hashes and fails closed at capacity without eviction',
      () {
    final guard = ZapNwcAttemptGuard(capacity: 1);
    for (final value in ['', 'x' * 64, 'ab' * 31, 'ab' * 33, 'ab ' * 22]) {
      expect(guard.reserve(network: bitcoin, paymentHash: value),
          ZapNwcAttemptReservation.invalid);
    }
    expect(guard.reserve(network: bitcoin, paymentHash: hash),
        ZapNwcAttemptReservation.reserved);
    expect(guard.reserve(network: bitcoin, paymentHash: 'cd' * 32),
        ZapNwcAttemptReservation.full);
    expect(guard.reserve(network: bitcoin, paymentHash: hash),
        ZapNwcAttemptReservation.duplicate);
  });

  test('bounds configuration and a new instance forgets prior attempts', () {
    expect(() => ZapNwcAttemptGuard(capacity: 0), throwsRangeError);
    expect(() => ZapNwcAttemptGuard(capacity: 513), throwsRangeError);
    final first = ZapNwcAttemptGuard();
    final second = ZapNwcAttemptGuard();
    expect(first.reserve(network: bitcoin, paymentHash: hash),
        ZapNwcAttemptReservation.reserved);
    // This shows why the guard must not be used as production protection.
    expect(second.reserve(network: bitcoin, paymentHash: hash),
        ZapNwcAttemptReservation.reserved);
  });
}
