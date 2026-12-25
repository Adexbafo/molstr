import 'package:path_provider/path_provider.dart';

import 'zap_invoice_preflight.dart';
import 'zap_nwc_attempt_journal.dart';
import 'zap_nwc_journal_continuity.dart';
import 'zap_sqlite_library.dart';

/// An installation-wide, local snapshot, never payment or retry authority.
/// No account ownership is inferred from the hash or recorded wallet key.
class ZapRecoveryReadResult {
  const ZapRecoveryReadResult._(this.paymentHash, this.continuityStatus,
      {this.lookup});

  final String paymentHash;
  final ZapNwcJournalContinuityStatus continuityStatus;
  final ZapNwcJournalLookup? lookup;
}

/// Reads only the existing private journal and its external continuity anchor.
/// Independent of routing, sign-in, connected-wallet secrets and the payment
/// runtime: recovering a record must not initialize a payment coordinator.
///
/// Null means invalid input, rejected before storage access. Missing/broken
/// continuity is reported without provisioning, migration, reset or repair.
/// Found, absent and unavailable records all remain unsafe to retry.
Future<ZapRecoveryReadResult?> readLocalZapRecoveryRecord(
    String paymentHash) async {
  final normalized = paymentHash.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalized)) return null;

  ZapRecoveryReadResult unavailable() => ZapRecoveryReadResult._(
      normalized, ZapNwcJournalContinuityStatus.unavailable);
  try {
    if (probeZapSqliteRuntime() != ZapSqliteRuntimeStatus.ready) {
      return unavailable();
    }
    final root = await getApplicationSupportDirectory();
    final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: root.path,
        continuityStorage: SecureZapJournalContinuityStorage());
    final opened = await continuity.openExisting();
    if (opened.status != ZapNwcJournalContinuityStatus.ready ||
        opened.journal == null) {
      return ZapRecoveryReadResult._(normalized, opened.status);
    }
    final lookup = await opened.journal!
        .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: normalized);
    return ZapRecoveryReadResult._(
        normalized, ZapNwcJournalContinuityStatus.ready,
        lookup: lookup);
  } catch (_) {
    // Never log hashes, wallet keys, anchors, private paths or raw exceptions.
    return unavailable();
  }
}
