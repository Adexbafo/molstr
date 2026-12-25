# Restore and migration design — replacement source package R2

## Decision and scope

The owner approved design/coverage review and bounded local-identity restore
before committing, on top of c46fb911 plus the already validated uncommitted
six-path Wallet-status batch. This R2 document supersedes the missing initial
restore handoff, not the accepted Wallet changes. R2 is reconstructed source
with new tests/checksums; it is not claimed byte-identical to the lost package.

All three existing environments—legacy Android, Android Dev and Linux normal
session—contain irreplaceable state. No real recovery file, installed data,
wallet/provider operation, signing permission, journal/anchor or OS keyring was
used to implement/test this increment. No application build/install or migration
execution is authorized. Synthetic native fixture compilation is not a device
build or platform restoration acceptance.

**Selected implementation:** existing encrypted `.molbak` plus separate secret
`.molkey` recover one local identity into an empty identity registry, only after
public-identity review and explicit confirmation. Existing recovery primitives
and file format are reused unchanged. No new cryptographic construction or
cryptographic-strength assessment is part of this work.

**Not implemented:** account merge, signer replacement, full-app archive/import,
legacy Android replacement, Linux keyring transfer, wallet credential migration,
journal/anchor portability or source removal. Key recovery is not app migration.

## Platform and signing boundaries

| Scenario | Boundary / disposition |
|---|---|
| Legacy Android debug → stable release | A differently signed legacy app occupying `com.rizful.molstr` cannot be assumed to accept an ordinary release update. BLOCKED pending separately designed/tested preservation and migration procedure. No uninstall/reset, signature bypass or use of the debug key for release. |
| Existing Android Dev update | `com.rizful.molstr.debug` and established Dev signer form a separate channel. Same-channel compatible update does not prove legacy→stable migration. No update authorized here. |
| Compatible stable update | Established stable signer, package, version-code policy and supported data versions still need independently authorized artifact/runtime acceptance. No release-signed stable APK has been distributed, owner-reported. |
| Empty isolated identity target | New bounded source flow; actual OS storage/file-provider/native-runtime acceptance is still pending on a separately approved disposable target. Existing real installations are not such targets. |
| Linux bundle update | Retain complete-bundle/launcher approach in the normal session. No VM requirement. Preserve accounts/preferences/messages/wallet/keyring state and never run competing versions against the same namespace. |
| Linux recovery/transfer | Binary bundle is not data backup. Supported keyring/session/API-level recovery, local state schemas and authority mapping remain unresolved; raw keyring file copying is not approved. |

Owner-designated stable public certificate SHA-256:
`9c51ef6e66b2f5f5c372e32130132b15ce1560abcce7b08238d914b21e86fa62`.
Historical Dev public certificate SHA-256:
`473eb8c9799e8afbe24a517acea7aff3919a6e6392e6bc210c246cc34bb7be63`.
The owner reports a dedicated stable `PrivateKeyEntry` and signing-recovery
arrangements. No secret inspection, rotation, signing-key generation or recovery
drill was performed here. This inventory is not proof of a future artifact's
signer, installed version or source provenance. Retained binaries are not
permission to roll back data/journals.

## Supported-data matrix

| Data / authority | One-local-identity coverage | Complete-migration requirement |
|---|---|---|
| One local Nostr identity | Source implementation supports explicit recovery into empty identity registry, selects it after public npub confirmation | Disposable-target OS/native/file-provider acceptance; independent public identity comparison |
| Multiple/existing identities and selection | No merge/replacement; nonempty, malformed, legacy, active-only and recovered-target credential markers reject | Explicit type/account/conflict/selection mapping with durable failure protocol |
| Amber | Not exported/restored | External signer recovery/reconnect with existing explicit-load consent and no broader permissions |
| Remote signer | Not exported/restored | Remote authority/session recovery; a public key alone is not signing authority |
| Settings/relays/routing | Not restored | Versioned validation, per-account mapping, routing and notification consent; defaults are not restored consent |
| Published profiles/follows/lists | Not restored; relay retention may permit later retrieval | Distinguish relay snapshots from unpublished/local-only state; do not promise completeness |
| Messages/conversations | Not restored | Specify archive/redelivery coverage and decryption authority; relay retention/deletion/expiry prevents key-only completeness guarantees |
| Attachments | Not restored | Both message descriptor and retained ciphertext object required; no plaintext fallback |
| NWC credentials/mode | Not read/imported/changed by restore API | Reviewed transfer and account/wallet authority mapping; reconnect does not restore anti-repeat history |
| Permanent payment reservations | Not opened, copied, reset, recreated or changed | Preserve monotonic permanent reservations and address original history/authority continuity before any migration claim |
| Secure continuity anchor | Not read/imported/changed by restore API | Proven relationship to the correct journal and fail-closed partial/missing/mismatch behavior; no standalone adoption |
| Linux OS keyring/session | Not transferred | Supported target/session procedure and disposable acceptance, not raw keyring-file copying |
| APK/Linux bundle | Not a data backup | Separate source pin, signer/hash, packaged runtime and supported update acceptance |

The restore admits empty identity-registry state, not proven emptiness of the
entire installation/keyring. It reads known registry markers and credentials for
the recovered public key, not every secure-storage item. Unrelated records are
preserved, not silently adopted as restored-account or wallet authority.

## Concrete schemas and source inventory

This is source inspection, not installed-data inspection or a complete migration
serialization manifest. No installed journal was opened for diagnostics.

- `lib/core/nostr/identity_service.dart`: legacy `molstr.identity.nsec`;
  JSON `molstr.accounts.list`; `molstr.active.pubkey`; per-public-key prefixes
  `molstr.nsec.`, `molstr.identity.type.`, `molstr.amber.package.`,
  `molstr.bunker.` and `molstr.bunker.session.`. Ordinary identity reads may
  migrate legacy state or tolerate malformed account lists. The restore review
  deliberately uses direct bounded-key reads rather than those APIs.
- `lib/core/payments/nwc_store.dart`: per-account `molstr.nwc.uri.<pubkey>` and
  `molstr.nwc.enc.<pubkey>`. The legacy global credential is deliberately not
  automatically assigned to an account; future migration must preserve this
  authority boundary rather than guess ownership.
- `lib/core/nostr/relay_settings.dart`: SharedPreferences `molstr.relays.v1`
  JSON URL/read/write rows. Future import must apply current URL/routing policy.
- `lib/main.dart`, `lib/core/network/tor_proxy_service.dart`: preferences include
  `appearance.theme`, `appearance.font`, `appearance.fontScale`,
  `privacy.loadImages`, `onboarding.introDone`, `notifications.systemEnabled`
  and `privacy.torProxy`. Routing must not silently bypass proxy requirements
  or reinterpret restored preferences as new owner consent.
- Nostr list/follow/curation sources use distinct versions/prefixes:
  `molstr.follows.v2.<viewer>`, `molstr.lists.v1.<kind>.<viewer>`,
  `molstr.blocks.v1.<viewer>`, `molstr.wot.v1.<viewer>`.
  Shared prefix/version-looking names do not establish cross-version semantics.
- `lib/features/messages/messages_page.dart` and
  `lib/core/nostr/private_messages.dart`: conversation/message/profile collections
  have in-memory state and relay retrieval/decryption dependencies. No complete
  durable conversation export is implemented by this increment.
- `lib/core/nostr/encrypted_attachment.dart`: descriptors include URL/type,
  decryption metadata, hashes and size. A local-key backup contains neither a
  complete message archive nor guaranteed retained ciphertext objects.
- `lib/core/payments/zap_nwc_attempt_journal.dart`: canonical permanent journal
  `zap_nwc_journal/attempts_v3.sqlite`, SQLite user version **3**, application ID
  **1297758032**, strict `attempts` and `journal_meta` schemas, unique request IDs
  and continuity ID. Existing validation/sidecar rules are not an import protocol.
- `lib/core/payments/zap_nwc_journal_continuity.dart`: independent secure anchor
  `molstr.zap.nwc_attempt_journal.continuity.v3`. Nostr key recovery does not
  reconstruct payment history or prove journal continuity.
- `lib/core/payments/zap_sqlite_replay_store.dart`: separate experimental replay
  classification, user version **1**, application ID **1297769306**; explicitly
  not production payment-attempt-journal migration. Never substitute it for
  permanent reservations.

There is no one whole-app migration-version envelope here. App version alone
cannot establish compatibility of credentials, preferences, journal/anchor and
external authorities. Unknown/newer/malformed schemas require a stop, not silent
reset, fail-open parsing, downgrade or a replacement empty journal.

## Full migration contract — design requirements, not executable migration

1. **Source inventory:** pin source package/signing identity, app/schema versions,
   supported local categories and external authorities, without dumping secrets
   in diagnostic reports. Owner reports of no pending/unknown payments are not
   independent reconciliation and never make reservation history disposable.
2. **Destination policy:** separately authorized target channel/platform and
   conflict rules. Existing real environments cannot be used as disposable tests.
   No implicit account merge or permission expansion.
3. **Content contract:** versioned bounded records, explicit inclusion/exclusion,
   identity/account relationships and compatibility validation. Use established
   reviewed protection components rather than a new crypto format. Do not omit
   unsupported state while describing the result as a complete backup.
4. **Consistency:** define supported quiescence and a consistent export point.
   Live filesystem copying can omit sidecars or mismatch secure storage and
   preferences. Production-file copying for experiments is not authorized.
5. **Staging/activation:** validate all supported input and relationships before
   activation. Filesystem and secure-storage operations are not one transaction;
   complete migration needs a durable staging/commit/restart protocol and reviewed
   recovery procedure. No destructive rollback or credential deletion to conceal
   a failed import.
6. **Payment continuity:** preserve permanent reservations and journal/anchor
   correspondence. Missing/mismatched/partial state must not become a clean/new
   payment history. NWC reconnection is not continuity restoration, and unknown
   outcomes never become a retry authorization through migration.
7. **Rollback/dual-copy limits:** ordinary local state cannot universally detect
   paired/full-device rollback or all cross-device/cross-wallet repeated intents.
   Two usable copies do not prove payment anti-repeat safety. No local metadata
   field in this increment solves those limits.
8. **External authority:** signer approvals, wallet permissions and remote sessions
   require their own supported owner procedures. No unsolicited prompts, broader
   permissions, automatic verification or real payments as a test shortcut.
9. **Acceptance:** test the exact advertised categories on isolated disposable
   targets; treat key recovery, compatible stable upgrade and legacy signature
   transition as different gates. Source retention/removal needs an independently
   agreed procedure; current authorization prohibits legacy removal.

A full archive format, journal/anchor portability protocol, complete transactional
storage/restart design and source-removal procedure remain **BLOCKERS**, not
implemented features. This document states the required contract and coverage;
it is not evidence those blockers have been solved.

## Bounded restore safety/write contract

- Page mount performs no file/key read. Acknowledgement and explicit file picks
  precede recovery. Exact expected lengths and bounded local reads are enforced.
  Existing native recovery is unchanged; no secret is displayed/copied/shared.
- Review shows only public npub for independent comparison. It binds service,
  credential generation, destination snapshot, UI/lifecycle context and bounded
  age. Wrong key/service, stale context or consumed approval cannot be imported.
- Legacy marker presence, active marker presence, malformed/nonempty registry
  and any recovered-target key/type/Amber/bunker/session marker reject, including
  empty-string marker values. Null registry or valid JSON empty list is admitted.
- Process-local credential mutations are refused while restore owns admission.
  This is not an OS transaction, cross-process lock or general credential-store
  serialization redesign. Other identity behavior outside restore is retained.
- The explicit final approval authorizes exactly four writes: new nsec, local
  identity type, one-entry registry, active public key. No deletion, account merge,
  signer replacement, wallet/journal/anchor write or network/signing call is made
  by the import method.
- Any failure/context loss after write admission is possibly partial. A platform
  call can complete a side effect before reporting error. No automatic rollback,
  cleanup or retry is attempted; current page/service blocks repeat restore after
  partial-write failure. This is not a persistent uncertainty ledger. Restarting
  or clearing credentials is not a prescribed workaround.
- Timers and lifecycle/account invalidation retire review eligibility; an explicit
  OS picker may background the app, but a result still backgrounded is rejected.
  Cancelled public reviews cannot be resurrected through a queued approval.
- Buffer clearing is best-effort only: immutable Dart strings, native/plugin
  memory and file-provider copies cannot be guaranteed erased. No secure-deletion
  claim is made. Files must remain separate and secret.

## Entry points and refresh

Onboarding → Import an existing key → Restore encrypted local identity returns
success through the existing onboarding result path. Selecting the identity can
enable ordinary app/relay behavior; this flow is not a global offline guarantee.
The accepted Wallet-status batch still prevents automatic NWC status/balance
verification when credentials are locally loaded.

Settings → Hybrid encrypted backup → Restore encrypted local identity clears
in-memory backup bytes before navigation. Successful return instructs reopening
MolStr to load the selected identity in the existing shell; it does not add an
automatic restart/network refresh. Existing Test recovery from exported files
remains test-only, not a key import.

## Release and preservation gates

See the R2 handoff for newly executed fixture counts, exact analyzed paths and
patch verification. Historical initial-package test counts are not reused as R2
evidence. Stopwatch-based two-minute expiration is checked in code; fake-time
widget timer pumping alone is not proof that real elapsed-time expiry occurred.

Before any recovery-readiness claim: combined full local source gate; agreed
source commit; separately authorized build and disposable OS file-provider,
native-runtime and secure-storage acceptance. Review wrong pair/size, cancellation,
conflicts, lifecycle/account changes and partial writes on that bounded target.
No new real payment is needed. Complete migration and legacy replacement remain
blocked until their broader contract is separately implemented/reviewed/tested.

No commit/push in the owner's repository, application build/install, production
recovery/import, migration, uninstall/reset, key generation/rotation or release
publication is part of this source handoff.
