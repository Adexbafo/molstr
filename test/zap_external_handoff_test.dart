import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_external_handoff.dart';

void main() {
  final invoice = File('test/fixtures/zap_validation/invoice.txt')
      .readAsStringSync()
      .trim();
  final at =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
  late int generation;
  late bool ready;
  late DateTime now;
  late Duration elapsed;

  ExternalZapHandoff make({String? value, int amount = 21000}) =>
      ExternalZapHandoff(
        invoice: value ?? invoice,
        amountMsats: amount,
        senderPubkey: 'sender',
        routingGeneration: 3,
        readRoutingGeneration: () => generation,
        isRouteReady: () => ready,
        clock: () => now,
        elapsed: () => elapsed,
      );

  setUp(() {
    generation = 3;
    ready = true;
    now = at;
    elapsed = Duration.zero;
  });

  test('valid acquired invoice permits original sender only', () {
    final handoff = make();
    expect(handoff.permitsSender('sender'), isTrue);
    expect(handoff.permitsSender('other'), isFalse);
    expect(handoff.permitsSender('sender'), isFalse);
  });
  test('route generation changes permanently invalidate even after A B A', () {
    final handoff = make();
    generation++;
    expect(handoff.isCurrent, isFalse);
    generation--;
    expect(handoff.isCurrent, isFalse);
  });
  test('unavailable route fails closed', () {
    final handoff = make();
    ready = false;
    expect(handoff.isCurrent, isFalse);
    ready = true;
    expect(handoff.isCurrent, isFalse);
  });
  test('wall-clock expiry removes authority', () {
    final handoff = make();
    now = now.add(const Duration(days: 1));
    expect(handoff.isCurrent, isFalse);
  });
  test('monotonic retention limit applies despite frozen wall clock', () {
    final handoff = make();
    elapsed = const Duration(minutes: 10);
    expect(handoff.isCurrent, isFalse);
  });
  test('backwards monotonic source fails closed', () {
    final handoff = make();
    elapsed = const Duration(seconds: -1);
    expect(handoff.isCurrent, isFalse);
  });
  test('malformed invoice and mismatched amount fail closed', () {
    expect(make(value: 'lightning:$invoice').isCurrent, isFalse);
    expect(make(amount: 1000).isCurrent, isFalse);
  });
  test('explicit invalidation and sign-out cannot be reversed', () {
    final handoff = make();
    handoff.invalidate();
    expect(handoff.isCurrent, isFalse);
    expect(make().permitsSender(null), isFalse);
  });
}
