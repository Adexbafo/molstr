import 'zap_invoice_preflight.dart';

/// Short-lived authority for manual external-wallet handoff of an invoice that
/// the acquisition path already signature-verified. Never authorizes NWC spend,
/// a badge, settlement claims, or replaying an invoice acquisition.
class ExternalZapHandoff {
  ExternalZapHandoff({
    required this.invoice,
    required this.amountMsats,
    required this.senderPubkey,
    required this.routingGeneration,
    required this.readRoutingGeneration,
    required this.isRouteReady,
    DateTime Function()? clock,
    Duration Function()? elapsed,
  })  : _clock = clock ?? DateTime.now,
        _elapsed = elapsed ?? _startClock() {
    _initialElapsed = _elapsed();
  }

  final String invoice;
  final int amountMsats;
  final String senderPubkey;
  final int routingGeneration;
  final int Function() readRoutingGeneration;
  final bool Function() isRouteReady;
  final DateTime Function() _clock;
  final Duration Function() _elapsed;
  late final Duration _initialElapsed;
  bool _invalidated = false;

  static Duration Function() _startClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  void invalidate() => _invalidated = true;

  /// Rechecked before rendering QR data and after any asynchronous account
  /// read immediately before a platform call. A failed check is irreversible.
  bool get isCurrent {
    if (_invalidated) return false;
    try {
      final age = _elapsed() - _initialElapsed;
      if (age < Duration.zero ||
          age >= const Duration(minutes: 10) ||
          !isRouteReady() ||
          readRoutingGeneration() != routingGeneration ||
          !RegExp(r'^lnbc[0-9a-z]+$').hasMatch(invoice)) {
        invalidate();
        return false;
      }
      final parsed = preflightBolt11PaymentFields(
        invoice: invoice,
        expectedMsats: amountMsats,
        now: _clock(),
      );
      if (parsed.network != ZapInvoiceNetwork.bitcoin) {
        invalidate();
        return false;
      }
      return true;
    } catch (_) {
      invalidate();
      return false;
    }
  }

  bool permitsSender(String? currentSender) {
    if (currentSender != senderPubkey) invalidate();
    return isCurrent;
  }
}
