# Wallet authorization / uncertain reservation checkpoint

Base: **85b11ddf8196910c648c6ef557c917e10181679c** on
`field-hardening-0.1.1`. This is an incremental source patch, not the previous
combined UI/wallet patch. The base was fetched from the pushed branch exactly.

## Purpose and safety boundary

This batch reviews the first three remaining wallet gates: explicit payment
authorization, uncertain outcome/no-retry handling, and account/route/lifecycle
isolation across external Lightning and connected NWC. Two concrete gaps were
reproduced by failing regression tests, then fixed. Neither finding establishes
that an actual duplicate payment occurred.

No app bundle build, installation, real payment, remote wallet connection,
permission expansion, credential migration, payment-journal reset, database
schema change, cryptographic algorithm change or validation-rule relaxation is
included. Installed Android/Linux binaries and their data are unchanged. Manual
Home Connect, explicit Amber Load, desktop layout, FAB and restored Dev ribbon
are untouched. This does not enable automatic zapping, feed-wide receipt
checking, fetched avatar photos or remove any existing opt-in review step.

## 1. Connected-mode retirement survives parent rebuilds

Previously, `ZapSheet.didUpdateWidget` could reset its phase to the external
invoice form after a recipient/service/relay change, even after it had opened a
nested connected-wallet sheet. The child can own an independent payment attempt;
returning the parent to a fresh invoice form is not evidence that it is safe to
start another flow.

The original sheet now latches `_connectedFlowOpened` before opening the child.
The latch is separate from mutable presentation state and is never reset during
that sheet's lifetime. Widget updates cannot restore its form, manual invoice
authority or either start callback. This is intentionally conservative even if
the child is closed before any payment review or payment attempt.

Seven real-widget regressions cover replacement of recipient, note, relay
list, identity service, relay service and routing service, plus an in-place
relay-list edit. Each opens the real nested connected sheet, rebuilds the
original, closes the child and invokes queued original callbacks after an
inactive/resumed transition. They assert zero account reads, relay queries,
provider/callback requests, secure-storage operations or wallet launches. They
do not grant connected-sheet consent, provision a journal or simulate a real
payment. The recipient replacement case failed against the unmodified base.

This is a per-mounted-sheet fence, not a cross-device or business-intent lock.
Creating a fresh sheet or obtaining a fresh invoice does not make an uncertain
payment safe to repeat. The same note/amount can also describe intentional
separate payments; the app must not claim it can infer user intent from those
fields alone.

## 2. An unavailable reserve acknowledgement stays uncertain

`ZapNwcAttemptJournal.reserve` explicitly documents that a worker may commit
before its reply is lost. Both an ordinary failure and that acknowledgement-loss
case can return `unavailable`. The coordinator previously classified that result
as `stoppedBeforeReservation`, which overstated what was known about the local
reservation and made `requiresWalletHistoryCheck` false.

After entering `reserve`, an `unavailable` result now becomes `unknownOutcome`:

* `reservationCommitted == false` means commitment was **not positively
  acknowledged**, not proof that no record was committed.
* `publicationAttempted == false` remains a truthful observation; this failure
  does not proceed to the wallet-publication path.
* `requiresWalletHistoryCheck == true` and the consumed action cannot be reused.
* No automatic retry, journal clearing, lookup-to-spend conversion or new
  reservation path is introduced. Unavailability **before entering reserve**
  remains a pre-reservation stop.
* Confirmed busy/full/invalid results keep their existing clean-stop handling;
  duplicates/conflicts remain blocked, and acknowledged reservations stay
  permanent.

The connected-sheet unknown-outcome message now allows for an unconfirmed
reservation without falsely claiming that every unknown outcome has a confirmed
permanent record. Any record that does exist remains permanent, and unavailable
state is never permission to retry.

The real production-coordinator loopback regression injects a sidecar only into
its disposable test journal after continuity opening, exercising the actual
`reserve -> unavailable` path. It asserts uncertain classification, no additional
wallet publication, mandatory history check and consumed-action reuse rejection.
It failed against the base classification. This is **not** a reproduction of a
lost worker reply after an actual commit; it tests the shared ambiguous return
path. Existing crash/recovery checks exercise separate process-death boundaries.

## Reviewed boundaries retained

* UI captures account, wallet, recipient, relay and route generations before
  review awaits and checks them again before issuing the single-use action.
* The coordinator snapshots target/profile/relays and fences signer, wallet,
  profile and routing changes across signing, acquisition, reservation and the
  final synchronous publication gate.
* Actions and request objects are consumed once; busy or rejected work does not
  renew them. Concurrency capacity is held until non-cooperative work settles.
* External launch authority is retired before the platform call, regardless of
  true/false/error return. Copying or displaying an invoice is not payment proof.
* Pre-dispatch connected review expires on focus loss. Existing already-started
  signer activity transitions remain supported: this patch does not cancel every
  Amber inactive/resumed transition or request extra signer permissions.
* Recovery stays read-only. Not-found, broken continuity and backup rollback
  limitations do not establish safe retry. No reservations are released.

## Validation

* **438 Flutter passes / 0 skips across 37 selected serial files**, covering the
  new seven mode-retirement widgets, the six real coordinator scenarios
  (including the extended unavailable-reservation case), connected confirmation,
  external handoff, NWC store/configuration, routing, permanent journal,
  continuity, crash/recovery, invoice acquisition, receipt workflow/display and
  explicit signer-load regressions. Repeated red/green runs are not counted twice.
* **15 Python packaging tests passed.** Temporary APK/certificate output belongs
  to test fixtures; it is not a new installed-app build or signing identity.
* Targeted Dart analysis of all **six changed/new Dart files: no issues found**.
  All six passed formatting checks, and `git diff --check` passed.
* Before fixes, the recipient-rebuild widget failed because the terminal mode
  message disappeared. The extended real coordinator scenario failed with
  `stoppedBeforeReservation` instead of `unknownOutcome`. Both passed after fixes.
* The separately exported incremental patch is checked for clean forward/reverse
  application on the exact base and byte-for-byte candidate-file agreement.

This is **not a new full-project analyzer or full-suite pass**. A guarded
full-project analyzer attempt produced only its startup line and did not finish
within its 100-second limit; it was terminated, not counted as successful.
SDK-local memory wrappers, validation runners and caches are not shipped. The
user's base checkpoint had a clean analyzer, 1395 Flutter passes / 3 skips and
15 Python passes; those base results are not a rerun of this delta. Run the full
analyzer and full suite locally before committing. See the delivered apply guide
for guarded commands, checksum and the selected-file list.

## Still gated / next work

This is one targeted batch, not approval to enable production spending or the
per-note zapper display. Remaining review includes NWC connection permission and
secret handling, disconnect/revocation and response subscription cleanup, then
receipt/display privacy and freshness boundaries. No independent audit, hardware
signer timing, device payment acceptance or complete security guarantee is
established by local source tests.

A copied/scanned invoice cannot be revoked; permanent reservation is keyed to the
invoice payment hash, not a universal cross-wallet/cross-device user-intent ID.
Full-device rollback or an older matching database/anchor backup cannot be
reliably detected locally. Keep explicit no-retry warnings and require original
wallet-history review for uncertain work. Do not investigate by sending a second
payment. Any future build/install and any disposable-funds test need a separately
selected checkpoint and explicit authorization.
