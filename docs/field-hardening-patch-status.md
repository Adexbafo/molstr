# Bounded local-identity restore — replacement R2 source increment

On top of c46fb911 plus the validated uncommitted explicit Wallet-status batch.
See [migration design and supported-data matrix](restore-migration-design-c46fb911.md).

R2 reconstructs the missing initial restore handoff and has fresh validation and
checksums. It is not byte-identical to the lost patch. One encrypted local identity
can be explicitly reviewed/imported only into an empty identity registry. Existing,
legacy, malformed or recovered-target conflicting credentials stop without merge,
overwrite or signer replacement. Full app migration, legacy replacement, Linux
keyring transfer and payment-journal/anchor portability remain blocked.

Preserve the pending Wallet batch and all existing irreplaceable Android/Linux
state. No production files, keyring/journal reset, payment, broader permissions,
build/install, source commit/push or migration execution is authorized. See the R2
handoff for new fixture evidence; earlier lost-package counts are not R2 evidence.

---

# Explicit Wallet status increment on c46fb911

Source-only follow-up: hidden Wallet startup, local context reload and configuration
save no longer chain into NWC status/balance checks. The separate Check wallet
status action captures its reviewed view and rechecks exact stored connection
before requests and mode persistence. See
[scope, regressions and device boundaries](wallet-explicit-status-c46fb911.md).

Restore implementation and legacy/full-app migration remain explicitly deferred.
All existing Android/Linux state remains irreplaceable. This source increment is
not an app build/install, live wallet/provider read, payment, permission expansion,
journal reset or publication authorization. Candidate evidence is recorded in
the separate handoff; older results below remain historical.

---

# Acceptance/consent review increment on `6816a15`

The current source-only candidate is based on
`6816a1509d4533f6a867e23b22626f32e902a764`. See
[release-device-acceptance-6816a15.md](release-device-acceptance-6816a15.md) for
the evidence matrix, external/connected consent-retirement gaps, APK checkout
label rechecks, retained uncertainty/privacy rules and outstanding device/release
gates. This is not a rebuild/install, provider lookup, payment, permission
expansion, data migration or public-release authorization. Earlier patch entries
below are historical; do not reapply them on this base.

---

# Current receipt/display privacy increment on `21a64cc`

The current source-only increment is based on
`21a64cc4dd9edac0c1e767ef85ed93618857a436`. See
[zap-receipt-privacy-checkpoint.md](zap-receipt-privacy-checkpoint.md) for
irreversible observed-context retirement, pending-provider capacity tracking,
public-request-key attribution limits, validation and retained deployment gates.
No rebuild/install, real payment, credential/data migration, journal reset,
validation relaxation or automatic feature enablement is included. Earlier
checkpoint entries below are historical; do not reapply their patches here.

---

# Current NWC connection/read-lifetime increment on `85049fd`

The current source-only increment is based on
`85049fdf084b5669261965a80e0126ef40604127`. See
[nwc-connection-lifetime-checkpoint.md](nwc-connection-lifetime-checkpoint.md)
for credential-safe status display, advertised capability versus permission,
bounded/cancellable reads, socket cleanup, validation and retained revocation
limits. No rebuild/install, real payment, credential migration, journal reset,
schema change or feature-enablement approval is included. Previous checkpoint
entries below are historical; do not reapply their patches on this base.

---

# Current wallet authorization increment on `85b11dd`

The current source-only increment is based on
`85b11ddf8196910c648c6ef557c917e10181679c` and is described in
[wallet-authorization-reservation-checkpoint.md](wallet-authorization-reservation-checkpoint.md).
It preserves connected-mode retirement across parent rebuilds and treats an
unavailable reservation acknowledgement as uncertain. No rebuild/install,
real payment, data/schema change, journal reset or feature-enablement approval
is included. Earlier checkpoint entries below are historical; do not reapply
previous patches already committed in this base.

---

# Current combined increment on `633cce5`

The current source-only delta is based on
`633cce55ccec4757161b94dfef37d9d3db696251`, which already contains the user's
UI overhaul, restored Dev ribbon and Messages account-lifetime correction.
See [wallet-zap-display-checkpoint.md](wallet-zap-display-checkpoint.md) for the
combined wallet/receipt-display and relay-health/privacy-wording scope, current
validation limits and deferred build gates. This supersedes older base-relative
instructions below. Apply the new combined patch once, never the old wallet
patch on top. No rebuild, data reset or real payment is included.

---

# Wallet and note-zap display follow-up

The next source-only batch is relative to committed
`2d664e63470d43bb5911f45af1112fe4fac28ca4`, not the original baseline below.
See [wallet-zap-display-checkpoint.md](wallet-zap-display-checkpoint.md) for
wallet-context fixes, the explicitly checked key-avatar/observed-total display,
validation and later combined-build gates. No rebuild, install, data reset or
real payment is part of this increment. Do not reapply prior committed patches.

---

# Consolidated field-hardening source patch — status and release gates

Baseline: `fbf52ab9a6bf0f0b1618633e3bf1dd05656ec2db` source snapshot.
Version: **0.1.1+101**. This is a consolidated baseline-relative source patch,
including the original partial and checkpoint 2. Apply only the consolidated
patch to the untouched baseline; never stack it with either earlier patch.
The original partial download is preserved byte-for-byte.

## Implemented

1. **Amber/Tor account loading:** longer bounded Tor read windows, remembered-
   permission Amber list reads, cache retention and own-profile outage fallback;
   successful native signer replies wait for `onPostResume`, with pending work
   failed on activity destruction. Account switcher metadata now retains bounded,
   signed kind-0 snapshots across restarts and empty/outage relay results, with
   newest timestamp/lower-ID ordering. This is **display-only** data, never
   provider/payment authority. Profile feed renders without awaiting a second
   sequential pin lookup; offline refreshes preserve earlier engagement. Late
   identity/switcher loads cannot overwrite newer loads. These changes reduce
   avoidable startup stalls; they cannot make unreachable Tor/relays reachable.
2. **Android SQLite:** pinned Maven native AAR for arm64, armv7 and x86_64.
   Native runtime/version probes remain fail-closed. The AAR contents/hash were
   inspected, but complete APK packaging/device loading is still unverified.
3. **Moderation:** mutable NIP-51 muted users/notes plus explicitly local,
   account-namespaced blocks. Separate cache namespaces, input validation and
   signing-account checks. Note cards consult caches. Return/rebuild the feed
   after edits. Blocks do not prevent remote reading of public posts; broad
   poll/message/notification suppression is not claimed. Old ambiguous caches
   are not guessed into the new namespaces; refresh the signed mute list.
4. **Contacts/donations:** exact requested private-feedback npub and
   `molstrspt@rizful.com`; Monero unchanged. README donation address also corrected.
   The separate existing `MolStr@rizful.com` NIP-05 identity is not a donation
   instruction and is left unchanged.
5. **Zapstore updates:** no broken live pre-distribution link. Publication of
   the first real distribution remains the gate for a future active update URL.
6. **External-wallet invoices:** native signed mainnet/amount/expiry inspection,
   account/route/monotonic-age guards, invalidation on background/target changes,
   and one-shot wallet launch. Provider-proxied invoices require acknowledgment
   before QR/text/copy/open. No false exact-request-commitment claim or retry.
   Copied/scanned/handed-off invoices cannot be revoked by MolStr.
7. **Manual receipt badges:** Verify zaps → explicit Check receipts now. No
   provider enrollment from scrolling/opening the notice. Authenticated provider
   assertions only, bounded relay snapshot, deduplication/conflict exclusion,
   replacement rather than accumulation, short expiry and lifecycle/route
   invalidation. Replacing a note dismisses its stale modal. Automatic global
   totals and zap notifications remain disabled intentionally.
8. **Guarded NWC:** separate opt-in review/confirmation before any external invoice
   is requested. Native probes, confirmed first-install journal provisioning,
   signed-profile review and reconfirmation, exact sender/profile binding,
   permanent reserve-before-publish and no retry/reset/recreation path.
   Process-wide identity/wallet mutation fences invalidate A→B→A, including across
   distinct store instances and failed/in-flight credential writes. One shared
   coordinator holds capacity through settlement/cancellation. Unknown outcomes
   may have paid and stay permanently reserved. Wallet recovery is local/read-only;
   neither found nor absent rows authorize retries. Only request-committed invoices
   are eligible: a provider-proxied Rizful invoice can succeed manually while the
   NWC path intentionally rejects it. A wallet preimage is not a receipt badge or
   independent settlement proof. See `zap-security-status.md`.
9. **Experimental hybrid backup:** in-app Rust FFI ML-KEM-768 + X25519,
   HKDF-SHA256 and AES-256-GCM for one local private key. Distinct encrypted backup
   and high-entropy secret recovery exports, explicit consent, local round-trip
   verification and exported-file recovery test. No password fallback, clipboard,
   automatic import/network/logging. External signer keys cannot be exported.
   Diagnostics include a public Wycheproof known-answer vector plus round-trip
   and tamper rejection. Neither the format nor ML-KEM crate is independently
   audited. This does not upgrade Nostr, NIP-44, NWC or Lightning to PQ security.
   See `quantum-security.md` for exact layout, entropy/memory/OS-copy limitations.
10. **Version/build:** 0.1.1+101 with monotonic/release guardrails. Guards are not
    tamper-proof; distribution history still needs human verification.
11. **System font:** Android API-31+ native text shaping locates the actual OEM
    font bytes and Flutter registers a content-addressed family. Bounded SFNT/OTTO
    only; unsupported collection faces, variation-axis selection, older APIs and
    platform errors retain the safe fallback. Startup and selecting System default
    rerun detection. Kotlin helper API compilation passed; exact OEM appearance
    still needs devices. Linux font detection remains available.

## Validation

Final-tree evidence (Flutter 3.50.3 / Dart 3.14.3 on this host):

- **824 passed, 3 skipped across 113 of 114 test files**, in successful serial
  split runs, including the corrected backup-dialog test and external-wallet/
  receipt-modal reruns. Overlapping reruns are not counted twice. This is **not**
  a successful monolithic/full-suite run.
- **Blocked:** `test/android_field_findings_regression_test.dart` (14 declared
  tests) could not complete compilation in the 2-GiB sandbox. Clean-cache,
  bounded-heap and isolated attempts exhausted the compiler/available memory;
  the final isolated compiler exited unexpectedly. Do not describe these 14
  tests as passed on the final tree. Re-run that file and the full suite on a
  sufficiently provisioned host before release. Earlier checkpoint passes do
  not substitute for final-tree validation.
- All **51 changed/new Dart files** individually analyzed successfully with no
  errors or warnings; informational lints remain. This includes reanalysis of
  the last backup/export and zap-sheet edits.
- **4 Rust unit tests passed** with `cargo test --locked --lib`, including the
  public known-answer vector and mutation of every encrypted-envelope byte.
  Dart FFI tests execute the actual bundled host native asset, not fake crypto.
- Kotlin Android-font helper compiled against Android-15 public APIs with
  Kotlin 2.2.21. This is not a complete Gradle build or physical-device test.
- Source-patch hygiene, forward apply, reverse check and byte-exact baseline
  reconstruction are checked when packaging the consolidated deliverable.

The backup test originally used `pumpAndSettle` while an intentional busy spinner
continued behind its confirmation dialog; the test now advances the dialog
transition explicitly, then settles after confirmation. A profile test fixture
now uses genuinely signed kind-0 events rather than an all-zero mock signature.
Neither fix bypasses the production cryptography or consent gates.

## Mandatory release/device gates (not completed here)

- Full debug/release Gradle/NDK builds for supported ABIs, APK inspection and
  physical Android SQLite/native-asset runtime checks. Do not bypass signing guards.
- Amber + Orbot cold-start, permission, background/resume, account-switch and
  unreachable-network testing on the affected phones; Tor must never fall back
  directly. A remembered permission may need reapproval in Amber after an upgrade.
- Tiny-value controlled NWC acceptance only after reviewing the source, including
  dropped replies, crash/restart, missing/broken journal/anchor, A→B→A, route
  changes and wallet-history reconciliation. Never perform a real uncertain retry.
- Cross-platform offline backup/export/recovery, file-provider cache behavior and
  account/lifecycle changes. Keep an independent known-good recovery method.
- Exact custom-OEM-font appearance, TTC/variable-font fallback and Android API
  coverage. No claim that all OEM engines/default font variations are reproduced.
- Independent crypto/payment review, current dependency/advisory/license review,
  real release signing and first Zapstore distribution. No security certification,
  hardware rollback protection or quantum-safe Nostr claim is made.
