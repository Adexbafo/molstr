import 'zap_invoice_preflight.dart';

/// An in-memory reservation outcome, never authority to pay or retry.
enum ZapNwcAttemptReservation { reserved, duplicate, invalid, full }

/// Isolated, synchronous, single-isolate duplicate-reservation experiment.
///
/// No network or wallet code is called. Keys are retained without eviction or
/// release for this instance's lifetime; hitting the bound fails closed. This
/// is NOT a production payment journal: it cannot coordinate separate guards,
/// isolates, processes or devices, does not survive restart, and cannot detect
/// an old backup or data deletion. A fresh instance forgets every reservation.
/// It does not establish the authenticity of invoices, profiles, wallet, or
/// network. Never wire [ZapNwcAttemptReservation.reserved] to a payment path.
/// Payment hashes may reveal activity; do not log or expose this private state.
class ZapNwcAttemptGuard {
  ZapNwcAttemptGuard({this.capacity = 128}) {
    if (capacity < 1 || capacity > 512) {
      throw RangeError.range(capacity, 1, 512, 'capacity');
    }
  }

  final int capacity;
  final Set<String> _reserved = <String>{};

  /// Synchronous check-and-reserve in one isolate; never releases a reservation.
  /// The caller must pass the already-inspected network and payment hash. This
  /// alone is not sufficient to authorize payment or establish their validity.
  ZapNwcAttemptReservation reserve({
    required ZapInvoiceNetwork network,
    required String paymentHash,
  }) {
    if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(paymentHash)) {
      return ZapNwcAttemptReservation.invalid;
    }
    final key = '${network.name}:${paymentHash.toLowerCase()}';
    if (_reserved.contains(key)) return ZapNwcAttemptReservation.duplicate;
    if (_reserved.length >= capacity) return ZapNwcAttemptReservation.full;
    _reserved.add(key);
    return ZapNwcAttemptReservation.reserved;
  }
}
