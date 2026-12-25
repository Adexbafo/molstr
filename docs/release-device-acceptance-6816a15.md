# Wallet / receipt / release acceptance checkpoint on 6816a15

## Scope and interpretation

Required base: **6816a1509d4533f6a867e23b22626f32e902a764**, branch
`field-hardening-0.1.1`. This increment reviews both external Lightning and
connected NWC together. It changes only source-side consent retirement, APK
export labeling guards, regression fixtures and this evidence/checklist record.
It does not enable production spending or automatic receipt checking.

Status legend:

* **DEVICE-REPORTED**: the user observed the stated behavior on the identified
  development artifacts; not independent source/binary attestation or an audit.
* **FIXTURE**: existing/new controlled functional tests cover a boundary. Exact
  completed candidate counts are in the separate handoff guide. It is not a
  claim that a physical wallet, signer, OS or network passed that scenario.
* **PENDING**: evidence is missing or not executed on the new candidate.
* **SEPARATE CONSENT**: do not execute under this source-only authorization.
* **RELEASE BLOCKER**: must be resolved explicitly before public distribution.

No read of a web page or this document grants execution permission. Do not run
future device/network/funds steps merely because they are listed here. Preserve
all existing Android/Linux app identities, accounts, settings, chats, credentials,
keyrings and permanent attempt journals. No reset/reinstall/migration, background
provider checking, signer-permission expansion or public upload is included.

## Completed base evidence

For the **6816a15 development APK and Linux bundle**, the user reported:

| ID | Observation | Evidence/status |
|---|---|---|
| UI-1 | Android Dev updated, existing Dev data preserved, legacy MolStr untouched | DEVICE-REPORTED |
| UI-2 | Linux menu launcher updated; existing normal-session data preserved | DEVICE-REPORTED; no VM/new user required for this accepted in-place inspection |
| UI-3 | Extra inline DEV pill gone; corner ribbon retained, both platforms | DEVICE-REPORTED |
| UI-4 | Linux navigation labels and Local/Amber scrolling tags fixed | DEVICE-REPORTED |
| UI-5 | Amber profile details load after switching without Refresh, both platforms | DEVICE-REPORTED |
| UI-6 | First Home Connect after reopen works on both tested platforms | DEVICE-REPORTED for those runs; historical intermittency is not disproved |
| UI-7 | No new regression/error reported | DEVICE-REPORTED, bounded inspection |
| UI-8 | Explicit Amber message loading retained | Retained source/fixture boundary; user previously confirmed explicit Load works |

User full source checks for that base: **1473 Flutter passes / 3 skips**, analyzer
clean, **15 Python tests passed**. c61b33d inspection had Notifications working;
there was no reported notification regression in the 6816a15 follow-up. Keep
that evidence's actual origin rather than inventing a new notification event.
These results are not results for the unbuilt source increment below.

## Reproduced source gaps and fixes

### CONSENT-1: external invoice scope restoration

The external acquisition context predicate was reversible. A queued Copy/Launch
callback could observe an in-place relay-list edit, temporary credential mutation
or unavailable route and stop. Restoring the condition before the one-second
invoice tick could re-enable the old invoice's callback without new review.
A throwing route reader could also escape a callback rather than fail closed.

The predicate now latches the first observed failure for that acquisition/display
revision, including reader exceptions. Restoring values does not renew copy,
launch or QR authority. The existing tick safely retires visible data; getters
emit no synchronous build-time notification. A fresh explicit acquisition creates
a fresh revision through the existing UI; no request starts automatically.

This does not undo clipboard/QR disclosure or an external wallet action that
already happened. It cannot detect a transient change that was never observed
and emitted no routing/credential notification.

### CONSENT-2: connected final-review route availability

The connected sheet checked live route installation/support at review entry,
but its later dialog/await predicate checked generation only. A route could be
observed unavailable without a generation event and the old approval callback
could still proceed to a final account read. Backend checks could stop work,
but that is not a substitute for retiring the UI approval.

The UI predicate now checks live installation/support at every existing boundary,
fails closed on exceptions, and latches any observed failure. Restoring the route
cannot re-arm the same queued approval. On review unwind, before an attempt has
started, the sheet makes retirement explicit and requires close/new review.
No notifier is invoked synchronously by the predicate during a dialog build.
Once an attempt has started, existing signer-activity handling and backend
uncertain-outcome classification remain intact. This is not proof of a working
Tor connection or permission to weaken routing generation notifications.

### EXPORT-1: source labels during APK inspection

The exporter already verified a private APK snapshot and refused overwrite, but
recorded only the checkout state before external inspection tools ran. A dirty
checkout or different HEAD during inspection could still produce an export with
the earlier checkout label. It now requires a valid, unchanged, clean checkout
again immediately before creating the final export folder.

This is a two-observation labeling guard, **not** a lock on source, proof of
source-to-binary correspondence or a reproducible-build/signature audit. It
cannot detect source changes restored between observations or an old APK copied
into a clean newer checkout. Keep explicit provenance wording, fresh pinned
build commands, artifact hashes and certificate verification. No key, signature
scheme, permission or package/version policy changes.

## Acceptance matrix: both payment paths

| ID | Required boundary | Source and fixture evidence | Device status / next gate |
|---|---|---|---|
| EXT-1 | Merely opening a payment form sends nothing; external and connected flows must not coexist | `zap_sheet.dart`; `zap_payment_mode_retirement_test.dart`, `zap_external_wallet_hardening_test.dart` | PENDING dedicated no-spend device case; visual presence is not dispatch evidence |
| EXT-2 | External invoice context bound to account, note, recipient, relays, routing and expiry | `zap_external_handoff.dart`, acquisition and handoff guards; `zap_external_handoff_test.dart`, new CONSENT-1 cases | FIXTURE; real preparation/handoff requires SEPARATE CONSENT |
| EXT-3 | Exact amount/network/expiry/invoice validation, explicit proxied-invoice caveat | Existing invoice inspection/acquisition; external hardening fixtures | FIXTURE; validation algorithms unchanged; no human-payee/settlement guarantee |
| EXT-4 | At most one wallet launch; false/error return is not permission to dispatch again | Existing pre-platform retirement and tests for true/false/error, late disposal | FIXTURE; do not induce uncertain real payment outcomes |
| NWC-1 | `get_info` method advertising is not `pay_invoice` authorization | Wallet status and NWC fixtures (`nwc_info_probe_lifetime`, `nwc_readonly_cleanup`, wallet store/review tests) | FIXTURE; real wallet read/rejection requires SEPARATE CONSENT |
| NWC-2 | Exact captured account/wallet/recipient/amount/service/route context at final approval | Connected review tests plus CONSENT-2 route loss/throw/restoration cases; backend fences | FIXTURE; live signer timing still PENDING |
| NWC-3 | Preparation/journal provisioning is explicit, not a read-only operation | `connected_zap_sheet.dart`, guarded runtime and continuity; existing confirmation fixtures | FIXTURE; no live journal provisioning authorized by this review |
| NWC-4 | Scope loss before dispatch retires review; started signer transition is not misclassified as clean cancellation | Connected confirmation and coordinator fixtures; existing Amber active-attempt positive case retained | FIXTURE; device lifecycle acceptance PENDING and must not require extra signer permission |
| NWC-5 | One action/request, no alternate payment path or automatic spending retry | Coordinator/attempt guard/simulated transport/real reservation fixtures | FIXTURE; production spending not approved |

Fixture names in the matrix are repository test stems (`test/<stem>_test.dart`).
They identify evidence to inspect, not a claim that every test in the repository
was rerun for this increment. The handoff bundle records the actual run list in `acceptance-checks.json`.

## Uncertain outcomes and recovery

| ID | Boundary retained unchanged | Evidence / unresolved limitation |
|---|---|---|
| REC-1 | Entered reservation without trustworthy acknowledgement is uncertain, even with no observed publication | Production coordinator classification and guarded fixture coordinator regression; no clean-stop conversion |
| REC-2 | Confirmed reservations stay permanent across timeout/cancel/dispose/restart | Journal, continuity, reservation crash/recovery and response-phase fixtures |
| REC-3 | Missing row/broken continuity/unavailable storage is not proof of non-payment or permission to retry | `zap_recovery_reader.dart`, `features/wallet/zap_recovery_page.dart`; recovery reader/page fixtures |
| REC-4 | Recovery is local/read-only, never provisions or initializes payment runtime | Existing reader fixtures; do not copy/reset journals or anchors |
| REC-5 | A journal row, preimage or wallet reply does not create receipt-display authority | Existing coordinator/receipt separation and display tests |
| REC-6 | Full-device/paired journal+anchor rollback and cross-wallet/new-invoice repetition cannot be universally detected locally | Documented limitation, not solved by these tests; original wallet-history reconciliation remains mandatory |

No journal/schema/coordinator rewrite is justified merely to mark this review
implemented. The inspected safeguards remain intact and are regression-tested.
A live unknown-outcome experiment is not an acceptance prerequisite. Use
controlled fixtures for crashes/lost replies; never submit a second real payment
or switch wallets to investigate uncertainty.

## Receipt/display privacy

| ID | Boundary retained unchanged | Evidence / device gate |
|---|---|---|
| RCP-1 | Per-note notice followed by separate explicit Check action; mounting/scrolling/opening notice does not contact providers | `verified_zap_button.dart`, session/privacy fixtures; live check requires SEPARATE CONSENT |
| RCP-2 | Current note/account/route/profile/cache scope and bounded age; observed loss cannot restore old evidence | `zap_receipt_session.dart`, workflow/resolver, prior restoration regressions |
| RCP-3 | Snapshot replacement, duplicate suppression, conflict exclusion; no persistent global total | Workflow/candidate/envelope/relay fixtures; validation unchanged |
| RCP-4 | Logical timeout is not transport settlement; shared UI-isolate capacity retained until started operations settle | Session/resolver/provider fixtures; permanently nonsettling transport intentionally remains fail-closed |
| RCP-5 | Overlapping public request-key placeholders plus that note's observed subtotal, not human donors/account badge | Existing avatar/display/semantics fixtures; no fetched zapper photos or anonymous-payload attribution |
| RCP-6 | Unchecked/unavailable is not zero; provider assertion is not complete history or independent settlement | Retained notice and legacy null validator; no automatic receipt notification/display enablement |

Do not create a new live payment to obtain display data. A later separately
approved receipt test can use an existing public test note after reviewing its
privacy disclosure, and must report empty/unavailable as such. Availability and
no obvious UI network activity are not independent packet-capture evidence.

## Release/update blockers

| ID | Requirement | Status |
|---|---|---|
| REL-1 | Pinned clean source, fresh build, private APK snapshot verification, unchanged checkout label, correct package/label/version/certificate | EXPORT-1 fixture hardening; actual new candidate artifacts PENDING |
| REL-2 | Compatible stable release signing/update policy and reconciliation of legacy debug occupying the release ID | RELEASE BLOCKER; no uninstall/key rotation/migration authorized; Dev remains separate |
| REL-3 | Stable release certificate ownership/backups/lineage and higher distribution version-code policy | RELEASE BLOCKER; no key generation, release build, tag or publication in this increment |
| REL-4 | Actual packaged native runtime/SQLite diagnostics and target-device acceptance | PENDING dedicated no-spend runtime evidence; source/native fixture success is not an APK/device probe result |
| REL-5 | Linux full bundle/launcher preservation, dependencies, and honest shared-data namespace | Base in-place inspection DEVICE-REPORTED; release portability/package/Flatpak permissions PENDING separately |
| REL-6 | Full local analyzer/Flutter/Python checks, exact reviewed delta, commit before build, complete artifact manifests | REQUIRED for this source increment; no incomplete run counts as a pass |
| REL-7 | Independent security review and transparent limits before a spending/public-release claim | NOT ESTABLISHED; tests and this matrix are not certification |

## Proposed next phases — not executed by this source authorization

1. **Local source gate:** apply once on the exact base, run complete analyzer,
   Flutter and Python checks, inspect only expected paths, then select a commit.
2. **Separately selected debug build:** preserve established Dev certificate,
   Android legacy app/data, Linux normal-session namespace and complete bundle.
   Repeat visual/data/Connect checks without inferring release readiness.
3. **No-spend device scope:** agree an exact list first. Open/close forms without
   preparing invoices or approving journal/payment actions; reject/cancel
   unsolicited prompts. Test lifecycle/account changes before preparation only.
   Native diagnostics must not become a shortcut to journal provisioning.
4. **Optional read/network checks, separately approved:** bounded wallet
   `get_info`/balance reads, cancellation/permission denial, or one existing-note
   receipt check after its disclosure. These reveal network information even
   though they do not spend. No new credential pairing/permission expansion as
   an implicit precondition; mark unavailable cases NOT RUN.
5. **Invoice preparation or disposable-funds acceptance, only after explicit
   separate authorization and prerequisite evidence:** agree one original
   wallet, maximum amount/fees, one target and stop rules. Do not deliberately
   cause uncertain real outcomes, repeat payments, clear journals or bypass a
   rejection. External and connected cases remain separately recorded.
6. **Release decision:** close signing/migration/version/device/package blockers
   explicitly before main/tag/release publication. Nothing here flips a flag.

## Report template

```text
Source commit / artifact hash / platform:
Case ID:
Status: PASS / FAIL / NOT RUN
Authorization scope (source / no-spend UI / explicit read / other):
Exact user action and first outcome:
Approximate timing / controls responsive:
Expected boundary preserved:
Public/redacted error:
Any unexpected prompt/network action/data change:
Follow-up needed (never an automatic payment retry):
```

Never include keys/seeds, NWC URIs, invoices/preimages, databases/journals,
keyrings, keystore passwords or private message screenshots in the report.
