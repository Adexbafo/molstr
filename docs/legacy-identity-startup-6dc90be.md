# Legacy identity initialization and first Wallet load — 6dc90be follow-up

## Finding and bounded scope

PR #1's P2 review found that the existing single-key → multi-account local
identity conversion increments the credential mutation generation inside
currentIdentity(). Wallet's configuration load and Monero's receiving-profile
load captured that generation before the read, then rejected the conversion as
an intervening account change. A legacy-format install could therefore need a
manual reload on first startup even though the intended identity was unchanged.

Two synthetic first-load widget tests reproduced the failure on exact baseline
`6dc90be8ca42a2b56a520cf8d77b25008f3ac061`, tree
`aef37613b4bd60b697fa69a62f60c002edc7b817`, before production source edits.
This is an availability correction, not permission to weaken account/consent
invalidation or to execute a production migration.

## Correction

IdentityService now exposes a **fresh local-load snapshot** path. It calls the
existing currentIdentity read seam and returns public identity metadata plus the
post-initialization generation. A stable read is accepted. A generation change
is accepted only when the same service records the exact successful clean-start
legacy initialization performed or joined by that load. A numeric +2 delta by
itself is not success evidence, and a failed conversion never records success.

The existing conversion is coalesced on the service so simultaneous local loads
do not repeat its writes. New loads may join that recognized in-flight conversion,
but ordinary pending credential mutations are not treated as initialization.
Clean-start conversion checks its generation before admission and between storage
steps; intervening account mutations stop remaining steps rather than permit an
old legacy read to overwrite the newly selected account.

Wallet uses this path only for initial/local configuration loading, then creates
a **new** view with a fresh generation after initialization. Its UI revision,
foreground, service, relay/routing, wallet-store generation and age boundaries
still apply throughout. The provisional startup object is never published as a
usable configuration view. Existing Connect/status/disconnect reviews keep their
strict defaults and cannot use this path to renew approval.

Monero uses the snapshot only before its initial receiving-profile query. Its
subsequent profile result/identity checks remain generation-bound. Copy, edit,
remove, signing and publication paths are not rebased or loosened.

The credential mutation fence is retained, including both entry/completion
increments and isMutatingCredentials during conversion. Older restore or payment
approvals stay stale even when a new local display load can finish successfully.

## What does not change

- No automatic NWC service/status/info/balance request, mode write or timer is
  added. Startup configuration remains local/unconfirmed until explicit status
  consent. Existing Monero profile retrieval can now complete; this is not a
  global offline or zero-relay-activity guarantee.
- No new persistent identity key/schema, secret export/import, account merge,
  signer-method conversion, signing permission or wallet authority is introduced.
- Existing legacy conversion still writes new local key, account registry and
  active public key, then deletes the superseded legacy key only after its
  preceding storage steps. This is existing identity initialization behavior,
  not the separate encrypted-file restore API or a globally zero-write startup.
- The encrypted local-identity restore's empty-registry rejection, explicit public
  approval, four-write contract, no-delete policy and partial-write stops remain.
- NWC credentials/mode, journal/anchor, routing, Android/Linux signing or package
  configuration, layouts, ribbons, version and lockfiles are unchanged.

## Failure and concurrency limits

This is not a transaction, cross-process lock, full-app migration or persistent
recovery protocol. Coalescing is per service. A different service/process is not
promised a universal seamless initialization under competing storage operations.
Recognized initialization is a private in-memory completion record, not signing
or spending authority and not a rollback-detection mechanism.

An already started internal conversion may finish after a page is retired or
backgrounded; the UI must not publish a view or start later wallet actions from
that retired load. No cancellation-as-rollback claim is made. Conversion storage
failures can be partial; the new local-load call returns no successful snapshot.
No automatic UI retry, cleanup or rollback is added. Existing internal legacy
conversion/retry semantics must not be confused with the encrypted-file restore
page's partial-write retry block. Do not use restart, data clearing or old-state
copying as a prescribed production recovery workaround.

All existing real environments remain irreplaceable. No real legacy key, recovery
file, keyring, journal, wallet/provider request, permission prompt, app build/install
or migration execution was used to implement/test this source correction.

## Synthetic regression evidence

- Two original first-load cases fail on the unmodified 6dc90be source: stored NWC
  configuration does not display and Monero's receiving profile does not load.
- 17 new service cases cover modern/empty reads, recognized conversion, simultaneous
  readers and in-flight joining, retained fence increments, stale UI context,
  account switches before/during conversion, write/deletion failures, rejection of
  arbitrary +2 generation changes, ordinary pending mutations, stale restore
  approval and existing nested saveIdentity behavior.
- 12 startup widget cases cover the two fixed failures, modern read-only startup,
  storage failure/no automatic retry, account changes before/after initialization,
  profile-query context loss, lifecycle/disposal/service replacement and combined
  Wallet/Monero initialization. NWC calls, signing/publication, mode/credential and
  continuity mutations are explicitly counted/rejected in the fixtures.
- The handoff records the complete selected preservation/analyzer/Python result.
  This document does not claim a new full local suite or physical-device pass.

## Handoff and PR sequence

Apply only the incremental patch on a clean 6dc90be feature-branch checkout, run the
complete local analyzer/Flutter/Python gate and report actual summaries/status.
Then separately agree the source commit/push. The existing PR updates with that
push; review the correction before resolving its discussion or merging develop.
Do not mark a running or old-head review as approval of new code. No new feature
batch, version bump, build/install, release promotion or publication is bundled.
