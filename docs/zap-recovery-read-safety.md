# Local wallet-zap recovery read safety

Source-only increment based on `field-hardening-0.1.1` at
`7268d855b0b12e509efff2ff46005669255576ed`.

## Recovery is installation-wide, not an account payment status

The permanent v3 attempt journal is shared across this installation's accounts
and wallets. Its hash lookup records the originally bound wallet service key,
not proof of ownership by the current account. Recovery must remain useful after
signing out, disconnecting a wallet or losing routing availability.

The new `readLocalZapRecoveryRecord` reader is independent of the guarded payment
runtime and installed routing service. It does not instantiate, bind or reset a
payment coordinator. It does not read an active identity, signing key or NWC
connection credential. It opens only the existing canonical journal under the
platform application-support directory, checks the real native SQLite runtime
and external secure-storage continuity anchor, then reads a Bitcoin payment-hash
correlation. No relay, provider or wallet is contacted.

It rejects invalid hashes before storage access. Each returned snapshot contains
the normalized hash that was actually read, continuity status and optional
journal lookup. Missing/broken continuity is reported without initialization,
migration, adoption, repair, reset or deletion. The platform path provider may
provide/create the normal application-support root; no journal artifacts or
anchor are created by recovery. The earlier coordinator lookup API and all
payment execution paths remain unchanged.

## View lifetime and privacy

- Results explicitly identify the **reviewed payment hash** and, if reserved,
  the **recorded wallet service key**. The screen explains its installation-wide
  scope rather than attributing a record to the active account or wallet.
- Text edits immediately clear the previous result, without automatically
  issuing another read. Selection-only changes keep the same reviewed result.
- A pending lookup captures the caller's identity/relay service objects, signer
  and wallet mutation generations, input value and view revision. It never
  calls those services to read credentials or access a relay. Replacement,
  A→B→A credential mutations, input edits or disposal discard stale completions.
- Leaving the resumed lifecycle state clears the entered hash and rendered
  correlation. Resuming cannot restore the old read. Context-generation changes
  are checked after awaits and on rebuild; this is not continuous observation
  of another process or a claim that storage cannot change between reads.
- **Clear view** affects only this screen's input/output. It does not clear a
  reservation, delete journal files, alter an anchor or cancel a payment. A
  local read already running may finish, but cannot repopulate the cleared view.
- Busy state starts synchronously and lasts until that read settles, even after
  input changes or Clear view. Duplicate clicks cannot queue overlapping reads
  in the same page instance. A disposed old page cannot overwrite a new page.
- The hash input disables suggestions, autocorrect and personalized IME learning.
  Overlong input is rejected rather than silently truncated into another hash.
  Clipboard contents are not read automatically and input is not logged.

No account or currently connected wallet is required. The caller-context fences
prevent reattribution of a delayed result; they do not filter the installation's
journal into per-account records or imply account ownership. A fresh explicit
lookup can still recover the original wallet's reservation after a context change.

## Interpretation remains conservative

**Found** means permanently reserved, not proof of payment or failure. Check the
original wallet history and never retry an uncertain attempt, including through
a different wallet. **Not found** does not prove non-payment or authorize retry:
another app/device/wallet or a same-anchor rollback may explain an absent row.
**Unavailable/broken** cannot establish payment status and never becomes an
empty-success result. Successful attempts also remain permanently reserved.

This is a local snapshot, not independent settlement evidence, live wallet
reconciliation or full-device rollback detection. There is no payment, retry,
reservation release, reset, migration or remote-revocation action on this screen.

## Tests

- `test/zap_recovery_reader_test.dart`: 17 cases with actual native SQLite and
  disposable journals, covering invalid input, normalized found/absent reads,
  uninitialized state without journal creation, missing/orphan/malformed or
  mismatched continuity, secure-storage failure, unavailable path provider and
  symlink rejection. Files, directories and anchor contents are compared before
  and after. Only fixture setup explicitly provisions/reserves test records.
- `test/zap_recovery_page_test.dart`: 24 widget cases for offline/signed-out
  recovery, exact hash/wallet labeling, conservative messages, edited hashes,
  held reads and input/focus/account/wallet/service changes, legal lifecycle
  paths, duplicate callbacks, Clear view, selection, disposal/reopen, overlong
  input and unavailable/broken continuity. Real journal reads are used; only
  platform paths/storage boundaries are mocked. Network/credential reads are
  forbidden, and the fixture database/anchor remain unchanged.
- Four focused baseline checks were independently reproduced in fresh test
  processes before editing: stale result after input edit, visible data after
  focus interruption, delayed result after an account-generation change, and
  offline recovery failing despite an existing valid journal. Fresh processes
  avoid coupling these checks to the old payment-runtime singleton's test zone.

Payment coordinator/native verification, signing/Amber behavior, wallet
configuration guards, journal schema/reservation/continuity implementations,
no-retry policy, Monero handoffs, Android channels and Linux identity are
unchanged. No app build, install, live payment, production data mutation or
release is part of this increment. Device acceptance remains a future explicitly
authorized checkpoint.
