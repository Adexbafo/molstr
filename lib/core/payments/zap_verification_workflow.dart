import '../nostr/nostr_event.dart';
import 'zap_invoice_preflight.dart';
import 'zap_provider_resolver.dart';
import 'zap_validation_candidate.dart';

/// A receipt and its separately supplied note and latest observed signed
/// profile. No receipt-provided URL is used as a provider lookup destination.
class ZapVerificationInput {
  const ZapVerificationInput(
      {required this.receipt, required this.target, required this.profile});
  final NostrEvent receipt;
  final NostrEvent target;
  final NostrEvent profile;
}

enum ZapWorkflowStatus { complete, partial, unavailable, invalidated, busy }

/// An isolated, relay-observed subtotal, not proof of settlement or a complete
/// global count. Deduplication is only within this one input snapshot: never
/// add or merge subtotals from separate batches. ZapReceiptSession supplies
/// the explicit-consent, expiring manual display boundary. Never use it to
/// authorize payment or automatic settlement notifications.
class ZapObservedAggregate {
  ZapObservedAggregate._(
      List<ZapValidationCandidate> entries,
      Map<String, int> msatsByTarget,
      this.ignoredDuplicates,
      this.conflictedPayments,
      this.unverifiedInputs)
      : entries = List.unmodifiable(entries),
        msatsByTarget = Map.unmodifiable(msatsByTarget);
  final List<ZapValidationCandidate> entries;
  final Map<String, int> msatsByTarget;
  final int ignoredDuplicates;
  final int conflictedPayments;
  final int unverifiedInputs;
}

class ZapWorkflowResult {
  ZapWorkflowResult._(this.status, this._aggregate, this._isCurrent,
      [this._evidence]);
  final ZapWorkflowStatus status;
  final ZapObservedAggregate? _aggregate;
  final bool Function() _isCurrent;
  final ZapAuthenticatedBatch? _evidence;

  /// Authenticated candidates including duplicates and conflicts, for an
  /// isolated replay guard. They are not settlement proof. Null means stale.
  ZapAuthenticatedBatch? currentEvidence() =>
      _evidence?.currentCandidates() == null ? null : _evidence;

  /// Null means unavailable/stale/empty, never an assertion of zero zaps.
  /// A non-null partial result is only an observed subtotal. Recheck every
  /// time before use; profile, routing and provider-cache expiry can invalidate
  /// it. This experimental result is not yet connected to a display.
  ZapObservedAggregate? currentAggregate() {
    try {
      return _isCurrent() ? _aggregate : null;
    } catch (_) {
      return null;
    }
  }
}

/// Evidence can only be minted by this workflow, not reconstructed from disk.
/// Always recheck currentCandidates at the point of use; replay records alone
/// never authenticate a receipt or a provider.
class ZapAuthenticatedBatch {
  ZapAuthenticatedBatch._(
      List<ZapValidationCandidate> candidates, this._current)
      : _candidates = List.unmodifiable(candidates);
  final List<ZapValidationCandidate> _candidates;
  final bool Function() _current;
  List<ZapValidationCandidate>? currentCandidates() {
    try {
      return _current() ? _candidates : null;
    } catch (_) {
      return null;
    }
  }
}

/// Experimental, bounded single-batch workflow. One instance permits one
/// active batch and at most [parallelism] worker operations. Applications must
/// share one instance rather than create unbounded instances. Every call takes
/// bounded snapshots before yielding; excess or malformed input fails closed.
///
/// [cancel] invalidates results and prevents new work, but cannot abort an
/// already-running isolate or shared provider operation. Slots stay occupied
/// until those operations actually settle. A routing change is additionally
/// handled by the production transport's own cancellation. Do not connect to
/// automatic UI behavior. The explicit ZapReceiptSession wrapper handles
/// cancellation, privacy consent, single-note display and authority expiry.
class ZapVerificationWorkflow {
  ZapVerificationWorkflow({
    required this.resolver,
    required this.routingGeneration,
    required this.isCurrentProfile,
    this.parallelism = 2,
  }) {
    if (parallelism < 1 || parallelism > 4) {
      throw ArgumentError('Invalid worker parallelism.');
    }
  }

  static const maxJobs = 64;
  static const maxBatchCharacters = 1000000;
  final ZapProviderResolver resolver;
  final int Function() routingGeneration;
  final bool Function(String recipient, String profileId) isCurrentProfile;
  final int parallelism;
  bool _busy = false;
  int _revision = 0;

  /// Prevents use of results and scheduling of further work. Does not release
  /// capacity early or pretend to cancel an already-running network operation.
  void cancel() => _revision++;

  Future<ZapWorkflowResult> inspect({
    required Iterable<ZapVerificationInput> inputs,
    required ZapInvoiceNetwork network,
    DateTime? now,
  }) async {
    ZapWorkflowResult empty(ZapWorkflowStatus status) =>
        ZapWorkflowResult._(status, null, () => false);
    if (_busy) return empty(ZapWorkflowStatus.busy);
    _busy = true;
    // A new accepted snapshot replaces, rather than adds to, older batches.
    // This prevents stale results from remaining current across refreshes.
    final revision = ++_revision;
    try {
      final generation = routingGeneration();
      bool current() {
        try {
          return revision == _revision && generation == routingGeneration();
        } catch (_) {
          return false;
        }
      }

      final source = inputs.take(maxJobs + 1).toList(growable: false);
      if (source.isEmpty || source.length > maxJobs) {
        return empty(ZapWorkflowStatus.unavailable);
      }
      var characters = 0;
      final snapshots = <ZapVerificationInput>[];
      for (final input in source) {
        final receipt = _snapshot(input.receipt, 4096, receipt: true);
        final target = _snapshot(input.target, 96000);
        final profile = _snapshot(input.profile, 16384);
        if (receipt == null || target == null || profile == null) {
          return empty(ZapWorkflowStatus.unavailable);
        }
        characters += receipt.chars + target.chars + profile.chars;
        if (characters > maxBatchCharacters) {
          return empty(ZapWorkflowStatus.unavailable);
        }
        snapshots.add(ZapVerificationInput(
            receipt: receipt.event,
            target: target.event,
            profile: profile.event));
      }
      if (!current()) return empty(ZapWorkflowStatus.invalidated);
      final at = now ?? DateTime.now();
      final results =
          List<ZapValidationCandidate?>.filled(snapshots.length, null);
      var next = 0;
      bool profileCurrent(String recipient, String id) {
        try {
          return current() && isCurrentProfile(recipient, id);
        } catch (_) {
          return false;
        }
      }

      Future<void> lane() async {
        while (current() && next < snapshots.length) {
          final index = next++;
          final item = snapshots[index];
          results[index] = await inspectZapCandidateOffThread(
            receipt: item.receipt,
            target: item.target,
            recipientProfile: item.profile,
            resolver: resolver,
            routingGeneration: routingGeneration,
            isCurrentProfile: profileCurrent,
            expectedNetwork: network,
            now: at,
          );
        }
      }

      final lanes =
          parallelism < snapshots.length ? parallelism : snapshots.length;
      await Future.wait(List.generate(lanes, (_) => lane()));
      if (!current()) return empty(ZapWorkflowStatus.invalidated);
      final valid = results.whereType<ZapValidationCandidate>().toList();
      final unverified = results.length - valid.length;
      if (valid.isEmpty) return empty(ZapWorkflowStatus.unavailable);
      final aggregated = _aggregate(valid, unverified);
      bool allCurrent() =>
          current() &&
          valid.every((item) => item.isStillCurrent(
              resolver: resolver,
              currentRoutingGeneration: routingGeneration,
              isCurrentProfile: profileCurrent));
      if (!allCurrent()) return empty(ZapWorkflowStatus.invalidated);
      final status = aggregated == null
          ? ZapWorkflowStatus.unavailable
          : unverified > 0 || aggregated.conflictedPayments > 0
              ? ZapWorkflowStatus.partial
              : ZapWorkflowStatus.complete;
      return ZapWorkflowResult._(status, aggregated, allCurrent,
          ZapAuthenticatedBatch._(valid, allCurrent));
    } catch (_) {
      return empty(ZapWorkflowStatus.unavailable);
    } finally {
      _busy = false;
    }
  }
}

typedef _Snapshot = ({NostrEvent event, int chars});

_Snapshot? _snapshot(NostrEvent event, int maxContent, {bool receipt = false}) {
  if (event.id.length != 64 ||
      event.pubkey.length != 64 ||
      event.sig.length != 128 ||
      event.content.length > maxContent ||
      event.tags.length > 128) {
    return null;
  }
  var tagChars = 0;
  final tags = <List<String>>[];
  for (final tag in event.tags) {
    if (tag.length > 16) return null;
    final copy = <String>[];
    for (var i = 0; i < tag.length; i++) {
      final value = tag[i];
      var limit = 2048;
      if (receipt && i == 1 && tag.isNotEmpty) {
        if (tag[0] == 'description') limit = 16384;
        if (tag[0] == 'bolt11') limit = 4096;
      }
      tagChars += value.length;
      if (value.length > limit || tagChars > 32768) return null;
      copy.add(value);
    }
    tags.add(copy);
  }
  return (
    event: NostrEvent(
        id: event.id,
        pubkey: event.pubkey,
        createdAt: event.createdAt,
        kind: event.kind,
        tags: tags,
        content: event.content,
        sig: event.sig),
    chars: tagChars + event.content.length + 256
  );
}

ZapObservedAggregate? _aggregate(
    List<ZapValidationCandidate> candidates, int unverified) {
  final groups = <String, List<ZapValidationCandidate>>{};
  for (final c in candidates) {
    (groups['${c.network.name}:${c.paymentHash}'] ??= []).add(c);
  }
  final selected = <ZapValidationCandidate>[];
  var conflicts = 0;
  var duplicates = 0;
  for (final group in groups.values) {
    final first = group.first;
    if (group.any((c) => !_samePayment(first, c))) {
      conflicts++;
      continue;
    }
    group.sort((a, b) => a.receiptId.compareTo(b.receiptId));
    selected.add(group.first);
    duplicates += group.length - 1;
  }
  if (selected.isEmpty) return null;
  selected.sort((a, b) {
    final target = a.targetId.compareTo(b.targetId);
    return target != 0 ? target : a.receiptId.compareTo(b.receiptId);
  });
  final limit = BigInt.parse('2100000000000000000');
  final sums = <String, BigInt>{};
  var total = BigInt.zero;
  for (final c in selected) {
    final amount = BigInt.from(c.amountMsats);
    total += amount;
    if (amount <= BigInt.zero || total > limit) return null;
    sums[c.targetId] = (sums[c.targetId] ?? BigInt.zero) + amount;
  }
  return ZapObservedAggregate._(
      selected,
      sums.map((key, value) => MapEntry(key, value.toInt())),
      duplicates,
      conflicts,
      unverified);
}

bool _samePayment(ZapValidationCandidate a, ZapValidationCandidate b) =>
    a.network == b.network &&
    a.paymentHash == b.paymentHash &&
    a.targetId == b.targetId &&
    a.recipientPubkey == b.recipientPubkey &&
    a.senderPubkey == b.senderPubkey &&
    a.requestId == b.requestId &&
    a.invoiceFingerprint == b.invoiceFingerprint &&
    a.amountMsats == b.amountMsats &&
    a.providerPubkey == b.providerPubkey &&
    a.profileId == b.profileId;
