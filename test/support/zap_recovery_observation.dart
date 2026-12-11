import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';

/// Test-only interpretation, not app recovery or permission to send. In
/// particular, a missing row cannot detect a restored older snapshot of the
/// same database file.
enum TestRecoveryObservation { unknown, unavailable }

TestRecoveryObservation observeRecovery(ZapNwcJournalLookup value) =>
    switch (value.status) {
      ZapNwcJournalLookupStatus.found ||
      ZapNwcJournalLookupStatus.notFound =>
        TestRecoveryObservation.unknown,
      ZapNwcJournalLookupStatus.invalid ||
      ZapNwcJournalLookupStatus.busy ||
      ZapNwcJournalLookupStatus.unavailable =>
        TestRecoveryObservation.unavailable,
    };
