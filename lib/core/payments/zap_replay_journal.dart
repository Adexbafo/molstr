import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../nostr/safe_json.dart';
import 'zap_invoice_preflight.dart';
import 'zap_replay_identity.dart';
import 'zap_verification_workflow.dart';

/// Experimental persistent replay *guard*, not a source of verified payments.
/// Only a batch minted by the verifier can be submitted. This journal stores
/// hashes, not receipt evidence; it cannot reconstruct or authenticate totals.
/// Use a private, app-owned directory. See zap-security-status.md for crash,
/// rollback, privacy, and platform limitations. Not wired to production.
enum ZapReplayStatus { applied, busy, unavailable, stale }

enum ZapReplayDisposition { firstSeen, alreadySeen, conflict }

class ZapReplayResult {
  ZapReplayResult._(this.status, Map<String, ZapReplayDisposition> decisions)
      : decisions = Map.unmodifiable(decisions);
  final ZapReplayStatus status;

  /// Keys are `network:paymentHash`; no result is authorization to display,
  /// merge subtotals or claim that a payment happened.
  final Map<String, ZapReplayDisposition> decisions;
}

/// One journal owns one explicit file path, scoped by its caller. All callers
/// of that path must obey the same exclusive lock-file protocol. No automatic
/// lock recovery, eviction, file recreation, or conflict removal is performed.
class ZapReplayJournal {
  ZapReplayJournal(this.path);
  final String path;
  static const maxEntries = 512;
  static const maxBytes = 131072;
  static final _hex = RegExp(r'^[0-9a-f]{64}$');

  /// Explicit first-time setup. Never invoke on a missing file during normal
  /// operation: missing state could mean loss or rollback. Failure leaves the
  /// journal unavailable. This is not a migration or recovery mechanism.
  Future<ZapReplayStatus> initializeNew() async {
    File? lock;
    try {
      lock = await _takeLock();
      if (lock == null) return ZapReplayStatus.busy;
      final file = File(path);
      await file.create(exclusive: true);
      final handle = await file.open(mode: FileMode.write);
      try {
        await handle.writeString(_encode({}));
        await handle.flush();
      } finally {
        await handle.close();
      }
      return ZapReplayStatus.applied;
    } catch (_) {
      return ZapReplayStatus.unavailable;
    } finally {
      if (lock != null) await _releaseLock(lock);
    }
  }

  /// Persists all locally authenticated candidates including conflicts, not
  /// just the selected subtotal. A failed write, missing/corrupt file, capacity
  /// limit, concurrent owner or stale batch never returns usable decisions.
  /// A write may have committed even if this returns unavailable/stale; retry
  /// from freshly verified evidence. Never add decisions as monetary totals.
  Future<ZapReplayResult> record(ZapAuthenticatedBatch batch) async {
    ZapReplayResult failure(ZapReplayStatus status) =>
        ZapReplayResult._(status, {});
    final candidates = batch.currentCandidates();
    if (candidates == null || candidates.isEmpty || candidates.length > 64) {
      return failure(ZapReplayStatus.stale);
    }
    File? lock;
    File? temp;
    try {
      lock = await _takeLock();
      if (lock == null) return failure(ZapReplayStatus.busy);
      if (batch.currentCandidates() == null) {
        return failure(ZapReplayStatus.stale);
      }
      final records = await _read();
      final incoming = <String, Set<String>>{};
      for (final candidate in candidates) {
        final key = '${candidate.network.name}:${candidate.paymentHash}';
        (incoming[key] ??= {}).add(zapReplayFingerprint(candidate));
      }
      final decisions = <String, ZapReplayDisposition>{};
      for (final key in incoming.keys.toList()..sort()) {
        final fingerprints = incoming[key]!;
        final existing = records[key];
        if (existing == 'conflict' ||
            fingerprints.length != 1 ||
            (existing != null && existing != fingerprints.single)) {
          records[key] = 'conflict';
          decisions[key] = ZapReplayDisposition.conflict;
        } else if (existing == null) {
          records[key] = fingerprints.single;
          decisions[key] = ZapReplayDisposition.firstSeen;
        } else {
          decisions[key] = ZapReplayDisposition.alreadySeen;
        }
      }
      if (records.length > maxEntries) {
        return failure(ZapReplayStatus.unavailable);
      }
      if (batch.currentCandidates() == null) {
        return failure(ZapReplayStatus.stale);
      }
      final random = Random.secure().nextInt(1 << 32);
      temp = File('$path.tmp.$random');
      await temp.create(exclusive: true);
      final handle = await temp.open(mode: FileMode.write);
      try {
        await handle.writeString(_encode(records));
        await handle.flush();
      } finally {
        await handle.close();
      }
      if (batch.currentCandidates() == null) {
        return failure(ZapReplayStatus.stale);
      }
      await temp.rename(path);
      temp = null;
      if (batch.currentCandidates() == null) {
        return failure(ZapReplayStatus.stale);
      }
      return ZapReplayResult._(ZapReplayStatus.applied, decisions);
    } catch (_) {
      return failure(ZapReplayStatus.unavailable);
    } finally {
      if (temp != null) {
        try {
          await temp.delete();
        } catch (_) {}
      }
      if (lock != null) await _releaseLock(lock);
    }
  }

  Future<File?> _takeLock() async {
    final lock = File('$path.lock');
    try {
      await lock.create(exclusive: true);
      return lock;
    } on FileSystemException {
      if (await lock.exists()) return null;
      rethrow;
    }
  }

  Future<void> _releaseLock(File lock) async {
    try {
      await lock.delete();
    } catch (_) {/* fail closed on the next call */}
  }

  Future<Map<String, String>> _read() async {
    final file = File(path);
    // Read at most one byte beyond the bound, even if another actor grows the
    // file while it is being read. The app-owned directory is still required.
    final bytes = await file
        .openRead(0, maxBytes + 1)
        .fold<List<int>>(<int>[], (buffer, chunk) => buffer..addAll(chunk));
    if (bytes.isEmpty || bytes.length > maxBytes) throw const FormatException();
    final raw = utf8.decode(bytes);
    final decoded = safeJsonDecode(raw, maxLength: maxBytes, maxDepth: 4);
    if (decoded is! Map ||
        decoded.length != 2 ||
        decoded['version'] != 1 ||
        decoded['records'] is! Map) {
      throw const FormatException();
    }
    final data = decoded['records'] as Map;
    if (data.length > maxEntries) throw const FormatException();
    final records = <String, String>{};
    for (final entry in data.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException();
      }
      final key = entry.key as String;
      final split = key.split(':');
      if (split.length != 2 ||
          !ZapInvoiceNetwork.values.any((n) => n.name == split[0]) ||
          !_hex.hasMatch(split[1]) ||
          (entry.value != 'conflict' &&
              !_hex.hasMatch(entry.value as String))) {
        throw const FormatException();
      }
      records[key] = entry.value as String;
    }
    return records;
  }

  String _encode(Map<String, String> records) {
    final sorted = {
      for (final key in records.keys.toList()..sort()) key: records[key]
    };
    final value = jsonEncode({'version': 1, 'records': sorted});
    if (utf8.encode(value).length > maxBytes) throw const FormatException();
    return value;
  }
}
