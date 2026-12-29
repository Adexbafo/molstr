# Configured-Wallet gap acceptance and remaining zap gates

## Disposition

**PASS: 20/20 additional host-widget cases, owner-executed and owner-reported.** This closes the selected L4/S8/S9/S10 gap-test execution slice. The earlier 12-case host slice remains separately accepted; these are two distinct fixture sets and receipts, not a newly executed 32-case batch.

The reviewer inspected the compact owner completion summary, not private raw logs, host files or a device. This is not a CI result, independent security audit, native-device acceptance or permission to enable payments. No production fix or Dart assertion change was required for the reported PASS.

## Source and test provenance

| Item | Value |
| --- | --- |
| Tested application source | `8e44c86645d0bc22fc51da48014dd4148405fe7c` |
| Pinned base tree, before the test addition | `0d6ec078747063624d4fd8ffd7ecce54868ee5e2` |
| Additional test path | `test/nwc_wallet_status_gap_test.dart` |
| Executed-original test size | 462 lines; 20 exact case names |
| Header-revised test size | 465 lines; same 20 exact case names |
| Executed-original test SHA-256 | `5d82a1b86dd3387d6810966978ff9fb11dfb47808d12e86def7d6ab815956565` |
| Header-revised test SHA-256 | `a2feb6f5677011fe22301bb380a5a78f5b1a0ff343181d181dfe53129a1aa42b` |
| Successful host runner | `wallet-gap-group-continuation-v1` |
| Successful continuation evidence basename | `MolStr-wallet-gap-group-continuation-p1m131x2` |
| Released continuation ZIP SHA-256 | `b51d4ead40e96c0671a33dae6335d6f67a3470bd88847c84863a5dcff4331efd` |
| Successful receipt | `PASS`, `Exact20Confirmed`, `complete=true`, exit `0`, confirmed `20` |
| Application version/package | `0.1.1+101` / `com.rizful.molstr`, unchanged |

The tested workspace contained the additional reviewed file; the base commit/tree does not imply that the test was already committed there. The original PR checkpoint at `52a0b78c83d953dea2b5a5842ddc0622dddb7ca4` added the byte-identical executed-original test and this document. A subsequent documentation-only revision replaces only the first header comment with an accurate owner-reported status and this acceptance-record path, removing the obsolete `RUN-PLAN.md` reference. All bytes after the original first line remain unchanged, including every executable statement and assertion. The original 462-line fixture and its SHA-256 remain the execution evidence; the 465-line header-revised file has a distinct SHA-256 and has not been rerun. No new test execution or result is claimed by the comment-only revision. The host execution harness is not integrated into application source.

Existing Android/Linux artifacts retain their original build provenance, including the retained fdf0299 exports. This test/document addition does not rebuild, relabel or install them. The prior host result remains documented in [configured-wallet-host-acceptance-317fbe5.md](configured-wallet-host-acceptance-317fbe5.md).

## Historical failure and separately approved continuation

The first exact-20 attempt, `MolStr-wallet-gap-v1-7w6k5d92`, remains **BLOCKED**. Its strict host parser omitted Dart's documented `group` metadata event. The 838-byte stream contained one each of start, suite, loading testStart, allSuites, loading testDone and group; no approved case or terminal successful done was established. Its exit `0` did not establish a test PASS.

The owner separately approved a narrow validated group-metadata parser correction and one guarded continuation. Group metadata does not create test success, infer acceptance from testCount, or override testDone.skipped. The new parser retained exact-name accounting and unknown-event/error/skip/terminal/exit guards. Local synthetic helper checks are distinct from application cases.

The continuation reused the existing isolated source/Pub/Cargo/toolchain/generated context, with zero input-resource-copy bytes, no repeated Pub resolution and no downloads reported. It used separate evidence and a new one-shot marker. Both historical and continuation markers remain consumed; neither may be removed or reused. Original failure evidence must not be relabelled PASS.

## Owner-reported successful outcome

| Coverage | Cases confirmed PASS |
| --- | ---: |
| L4 visible/hidden configured idle | 2 |
| S8 direct success without advertised balance, both saved modes | 2 |
| S9 protocol refusals and information/balance failures | 10 |
| S10 displayed redaction and pending-operation retirement | 6 |
| Total | 20 |

The shared receipt reports widget-tests started, all 20 exact cases PASS, an empty event-problem list and no monitor problem. It reports source files and historical evidence unchanged, fresh network namespace, reused generated context, zero resource-copy bytes, no downloads and no original-marker reuse. It reports 125 verified available crate archives; this is a cache-verification count, not an application-test count or assertion that every cross-platform crate was present.

The runner's successful complete result requires its accepted terminal success event and exact case completions in addition to exit zero. This statement describes the released runner and supplied summary, not a new independent raw-stream audit.

## Evidence limits

These tests use synthetic callbacks, identities, relays and mocked storage. They do not prove real network silence, native keyring behavior, actual sockets, installed-APK behavior, spending permission or settlement. Method advertising and a saved responding mode do not grant payment authority.

Injected TimeoutException outcomes are not real transport-timer or elapsed-stopwatch acceptance. UI text redaction assertions do not prove universal raw-log privacy. Real review-expiry timing and any other assertion not actually exercised remain unconfirmed. A network namespace is not a filesystem/mount sandbox; shared SDK/cache limitations remain.

Do not rerun the completed 12-case, 20-case, restore/handoff or process-restart slices merely to collect another PASS. Existing fixture definitions and historical targeted test logs are not fresh execution evidence for every native or platform boundary.

## ABI and native-runtime gate — explicitly retained

ABI means application binary interface: architecture and native calling/loading compatibility. Host Rust/toolchain success does not establish native Android compatibility. This is an acceptance gate, not a newly diagnosed defect.

| Target | Evidence established | Still required before the corresponding support/enablement claim |
| --- | --- | --- |
| Android arm64-v8a | Earlier native packaging inspection | Exact selected candidate's native runtime/loadability evidence on an approved ARM64 target |
| Android x86_64 | Earlier packaging and specific emulator restore/handoff/restart observations | Do not substitute those observations for the outstanding native-payment/receipt acceptance boundaries |
| Android armeabi-v7a | A historical candidate had only libdartjni.so, libdatastore_shared_counter.so and libsqlite3.so, not a complete app runtime | No 32-bit support claim; review final architecture policy and installation/distribution filtering. ARMv7 implementation is not automatically required |
| Linux x86_64 | Package/export and host-fixture evidence | Exact-bundle runtime acceptance in an isolated OS-user/session/keyring context; alternate HOME alone is insufficient |

Later candidate inspection must distinguish library inventory and ELF architecture checks from actual on-target loadability. Required bounded native checks include the invoice library and SQLite minimum-version/in-memory integrity probe. Availability remains fail-closed. A diagnostic must not silently provision/open/reset a payment journal or operate a live wallet. A mismatch stops for separately reviewed correction; no probe bypass, signing change, architecture-filter edit or automatic rebuild is authorized by this record.

These limits are consistent with [restore-shell-handoff-acceptance-fdf0299.md](restore-shell-handoff-acceptance-fdf0299.md) and the retained [release-device-acceptance-6816a15.md](release-device-acceptance-6816a15.md). Earlier APK inventories do not attest any future artifact.

## Finite remaining slices — plan, not execution authorization

| Slice | Bounded work | Exit / authority boundary |
| --- | --- | --- |
| Source checkpoint | Original checkpoint integrated only this record and the identical executed-original test; the comment-only follow-up clarifies the header and provenance without changing executable test content | No production delta or fresh execution claim; follow-up application, new commit and push each require the selected owner approval |
| Controlled non-spending integration | Reconcile existing external/NWC/receipt/coordinator/native evidence first; select only missing transport, cleanup, lifetime and native-runtime cases | Controlled fixtures only; no real credentials, journal mutation or live payment implied |
| One selected candidate/platform checkpoint | Inspect exact artifacts/ABIs, run approved no-spend native/UI/signer-cancellation/context checks on disposable targets | Build/install/target selection separately approved; actual wallet reads and public receipt queries need explicit network scope |
| Controlled payment acceptance | After prerequisite evidence and focused security review, propose one finite disposable-funds trial with wallet/recipient/amount/fee limits and reconciliation | External and connected paths recorded separately; no deliberate uncertain live outcomes or blind/alternate-wallet retries |

The evidence reconciliation is not permission to run every similarly named test. Existing relevant definitions include connected confirmation, external handoff/acquisition, simulated NWC transport, reservation/recovery, receipt session/workflow, invoice-library and SQLite fixtures. Their presence alone is not a new PASS. Freeze an explicit missing-case allowlist before the next execution request; no open-ended hardening campaign follows automatically.

## Display and release decisions remain separate

Manual per-note request-key placeholders plus a sats-observed subtotal can be accepted independently of sending payments, using existing public test evidence after an explicitly authorized receipt check. A new payment is not needed to create badge-test data. Keep notice followed by Check receipts now, snapshot replacement, deduplication, conflict exclusion, scope retirement and expiry. Unchecked/unavailable is not zero, public request keys are not verified human donors, and provider assertions are not complete history or independent settlement proof.

Fetched profile photos, automatic feed-wide checks/badges, persistent totals and notifications are optional new scopes. They are not prerequisites for the manual first-stage display and are not enabled here. Stable public signing/update compatibility, legacy-data preservation, distribution architecture policy, version progression, package acceptance, main/tag and publication remain separate release decisions.

## Preservation and closure

Keep both consumed exact-20 markers and attempts, prior 12-case evidence, source/caches and existing device/restore evidence. Do not upload private raw logs, NWC URIs, credentials, journals, recovery material or keyrings. Only sanitized receipts and public source/test evidence belong in this checkpoint.

This record closes the approved additional host-test execution slice without claiming native/platform or real-payment acceptance. No production change, commit, push, PR, merge, build, installation, restart, wallet action, permission expansion, ABI-policy change or release is performed by adding this document.
