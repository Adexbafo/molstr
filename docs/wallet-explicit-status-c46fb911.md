# Explicit wallet status checks — increment on c46fb911

## Scope

User base: `c46fb911a8ecf2053b49d2a5fe2fc09d8e5a4fe1`, branch `field-hardening-0.1.1`.

This source-only increment closes the automatic Wallet status path identified while finalizing the non-destructive device checklist. **Encrypted local-key restore implementation and legacy/full-app migration remain explicitly deferred.** All existing legacy Android, Android Dev and Linux normal-session state is irreplaceable. No reset, uninstall, keyring copying, permission expansion, journal/anchor modification, migration, app build/install, live wallet/provider operation or release publication is authorized by this source change.

Owner-reported base validation was analyzer clean, **1477 Flutter passes / 3 skips and 16 Python passes**. Those remain base results, not new full-suite results. The handoff evidence files list executed increment checks separately.

## Reproduced behavior

The real shell mounts Wallet in an `IndexedStack` even when another tab is shown. Wallet initialization called `_restore()`, which loaded local configuration and automatically invoked `_checkStatus()` when valid NWC credentials existed. That path could request wallet info, optionally request balance, and persist the responding encryption mode. Local context reload repeated that path. Saving a newly connected/unverified configuration also chained into status checking.

Four regression cases reproduced automatic calls before the fix: visible restoration, hidden IndexedStack restoration, reveal/remount, and explicit local context reload. These are controlled widget fixtures with synthetic credentials, storage and responses, not live-device/network observations. No automatic payment dispatch was alleged or reproduced.

## Implemented boundary

- `_restore()` only restores the existing configuration view. Startup, hidden-tab mounting, showing an already-mounted Wallet, remount and explicit context reload do not initiate Wallet NWC status/info/balance traffic or write the saved mode.
- `_connect()` retains its existing explicit service-information probe and reviewed configuration save. It no longer automatically follows a save with status/balance requests. The existing **Check wallet status** button is the separate action.
- The status button captures the rendered configuration view. An old callback cannot become new consent after a context reload. Existing foreground/account/wallet-generation/service/relay/routing/age guards still apply.
- Before each info attempt, after a response before mode persistence, and before a balance request, the exact stored connection (wallet key, secret and relay list) must still match the reviewed connection. Observed silent replacement fails closed even without a generation event.
- An explicit status action preserves existing two-mode compatibility behavior. A responding mode can be saved, and an advertised balance method can be queried under the same reviewed action. This is now disclosed in the existing help text. A protocol error response is not spending authorization; the established response-handling behavior is unchanged.
- A `@visibleForTesting` balance callback joins the existing info/probe seams so balance behavior is exercised with synthetic responses rather than a real wallet. Production still uses the established wallet transport when no test callback is provided.
- Existing UI layout, connected-payment preparation/confirmation, payment coordinator, permanent journal/schema/anchor, encryption implementations, credentials, permission policy, manual Home Connect and explicit Amber message loading are not changed.

This is not a global offline mode. Monero/profile/relay loading, app subscriptions and other ordinary application network behavior are separate from Wallet NWC status traffic. **Connect wallet**, Tools NWC tests, Check wallet status, receipt checking and payment preparation remain distinct explicitly initiated operations; they are not included in the proposed no-wallet-read inspection. No new automatic receipt checks are introduced.

An explicit request already started cannot necessarily be undone by cancellation. Existing guards prevent stale completions from updating the reviewed view or starting later steps after observed context loss; they do not revoke an already sent request. Tab visibility alone is not a new cancellation boundary for an already explicitly initiated status action. No explicit status action is selected in the proposed inspection below.

## Regression coverage

New `nwc_wallet_explicit_status_test.dart` contains 12 cases:

1. Visible restoration with valid saved credentials stays local and preserves storage/fence generation.
2. Hidden IndexedStack restoration stays local and preserves storage/fence generation.
3. Revealing hidden Wallet and remounting do not initiate a check.
4. Explicit context reload restores locally.
5. One explicit status action permits the existing two-mode info fallback, optional balance read and mode persistence; no periodic refresh follows.
6. Queued duplicates cannot start a second in-flight status action.
7. Focus loss during info prevents later mode persistence/balance; local reload does not repeat the read.
8. Old rendered status callback cannot revive after account-generation change and local reload; a new action still works.
9. Focus loss during the final identity read prevents any wallet request.
10. Silent stored connection replacement is rejected before a request.
11. Silent replacement during info prevents mode persistence and balance read.
12. Wallet credential-generation change retires a queued action without traffic.

Existing confirmation/restore-safety tests are updated to initiate status reads explicitly when testing response handling, redaction, route-listener cleanup and cancellation. They now expect configuration saves and local reloads to show **Wallet configured**, not unearned live **Wallet connected** status. Save-unverified coverage explicitly expects no chained status calls. No prior lifecycle/disconnect/account/route safety assertion is replaced with a weaker successful outcome.

Exact completed test counts, analyzer scope and forward/hash/reverse patch verification are recorded in the handoff, not inferred from this test list. A new complete local source gate remains required before selecting the next commit or build.

## Updated device-checklist disposition

The earlier **G-NWC** finding is addressed by this source increment and controlled regressions, **not yet by local full-suite acceptance or new device evidence**. It must not be called closed on a currently installed binary. There is still no authorization here for a new build/install.

Once the local source gate passes, a new commit is selected and a precise build/install scope is separately authorized:

| Lane | Included only when selected | Limits |
|---|---|---|
| Artifact/preservation | Actual Dev ID/label/certificate/hash, full Linux bundle/permanent launcher, matching-channel update, existing state retained | Legacy untouched; all retained data irreplaceable; no force/reinstall/reset; no concurrent Linux candidates or automatic old-binary/data rollback |
| Local UI | About/identity, existing shell/profile UI, open/close unprepared external form, open unacknowledged connected form and close | Do not tap Get Lightning invoice, acknowledge/Review connected-wallet zap, initialize journal, Copy/Open wallet or pay; eligibility missing means NOT RUN |
| Local runtime diagnostics | Explicit Tools Security Runtime Diagnostics Run Self-Test; record separate native/SQLite/hybrid statuses | No Tools NWC/relay tests; local self-tests do not prove Tor route, release-mode packaging or spending authority |
| Separately selected ordinary relay/signer activity | First Home Connect, existing-account profile synchronization, explicit Amber Load | Network/decrypt activity is not an offline check; no pairing or permission expansion; preserve first failure/timing and control responsiveness |
| Excluded | Status/info/balance, NWC connect/disconnect/mode changes, receipt/provider lookup, invoice/signing/payment preparation, journal provisioning, key export/import/restore, migration and publication | No live spending/uncertainty experiment or fabricated payment record; controlled fixtures remain the evidence |

In a later device run, opening Wallet may now display **Wallet configured** with unconfirmed status and no balance until the explicit check is used. That is the intended privacy behavior, not a connection regression. No visible prompt is not independent packet-capture evidence.

Report each Android/Linux case separately: candidate commit, artifact hash, case ID, PASS/FAIL/NOT RUN, exact first action/outcome, timing/responsiveness and redacted error. Do not include keys, NWC URIs, invoices/preimages/payment hashes, journals, raw credential-bearing logs or recovery files.

## Release gates still open

- Existing stable-release key/certificate and documented recovery arrangements were owner-inventoried; that is not a new artifact verification or tested signing-recovery drill.
- Current source version remains `0.1.1+101`. Future distribution version progression, actual release-mode artifact/native diagnostics and compatible stable upgrade acceptance remain separate.
- Legacy-debug replacement, complete app restoration and user-facing hybrid recovered-identity import remain deferred/unsupported, not silently solved by this patch.
- Full-device/paired journal rollback cannot be universally detected locally. No reported unknown payments is not permission to discard permanent reservations/anchors.
- Linux normal-session modes share data/keyrings; separate bundle paths are not isolation. Same-machine acceptance is not portability/Flatpak packaging acceptance.
- Remote repository protections, release approvals and independent security review are not established by source tests or this document.

## Source-tree provenance for this handoff

The public branch inspected during preparation still pointed to `6816a15`; the user's c46fb911 commit object was not available there. The assistant reconstructed the source tree from the previously delivered, user-validated eight-path patch on the exact 6816a15 base. The resulting baseline tree is:

```text
7d1bcb3eaa899cfe537dbe5d5d0dc1089f393eb2
```

A local snapshot commit was used solely to generate and test the incremental diff; it is **not** presented as the user's commit. The apply instructions must check the user's exact c46fb911 HEAD **and this whole source-tree ID**, plus a clean checkout and patch checksum. Any mismatch is a stop, not permission to force/reset/rebase or reapply the preceding patch. No push is required to use those guards.
