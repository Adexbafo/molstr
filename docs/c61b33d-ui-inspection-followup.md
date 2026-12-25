# UI/profile follow-up on c61b33d

Required base: `c61b33d26b185071192bca0ff76dd1303c266112`, branch
`field-hardening-0.1.1`. This is an incremental source patch, not another copy of
any previously applied wallet/UI/receipt patch.

## Device evidence reported by the user

The c61b33d Android Dev update succeeded, Dev data was preserved, and legacy
MolStr was untouched. Linux launched through its updated menu entry with Dev
identity and existing data preserved. Layout/FAB were acceptable. First Home
Connect after reopening worked on both tested platforms; Notifications worked.
No freezing or clipping was reported. These are passes for those runs, not proof
that the historical intermittent connection regression can never recur.

Remaining inspection findings: redundant inline DEV chip beside MolStr Dev;
Linux Notifications label splitting over lines; Local/Amber profile tag staying
fixed over scrolled notes; and an Amber profile needing manual Refresh after
switching accounts. The user clarified the profile case was after switching to
Amber, separately from intentional explicit message loading.

## Changes

* Remove only the redundant inline build-mode chip from AdaptiveShell. Keep
  `MolStr Dev`/`MolStr Profile` runtime naming, the corner DEV/PROFILE ribbon,
  About identity and platform package/channel behavior. Release remains MolStr.
* Measure desktop/tablet rail labels using the current theme/font/text scaler,
  with a 100–192 dp rail, one-line labels and full-label tooltips. At extreme
  scaling an ellipsis preserves room for content; labels must not wrap into a
  second line. This is still the desktop rail, not the Android bottom bar.
* Move the Local/Amber/Bunker chip out of main's fixed overlay into the profile
  banner's existing scrolling sliver. It scrolls away with the header on phones
  and desktop, with either a banner image or its gradient fallback. The pinned
  Notes/Polls/Replies tabs and FAB are retained.
* Bind ProfilePage work to a load generation and account/type, relay service and
  a captured configured-relay list. Account/service/list replacement starts its
  own load and clears the previous scope's content. Late callbacks cannot
  directly update the replacement scope's feed/error/pin/engagement/metadata
  state. The existing shared signed display cache can still retain observations
  across relay-list changes for the same public key; that is not fresh relay or
  payment authority. Main's existing account keys remain in place; directly
  retained ProfilePage widgets
  are also protected. Same-scope refresh requests still coalesce.
* Use existing signed, retained, account-keyed **display-only** metadata as a
  header fallback. A feed can return notes from a quorum/subset without the
  account's kind-0 metadata. If self metadata is still absent after the feed,
  perform one bounded lookup through the existing fetchDisplayProfiles API on
  the already configured relays. Display the result without requiring manual
  Refresh, including on the account's cards and profile editor. No new relays,
  signer call, provider URL, timer or automatic retry loop is introduced.

This reproduces and covers source-level missing-metadata and stale-scope cases;
it does **not** prove which relay response/timing caused the particular device
screenshots. A display lookup can still fail or return nothing; manual Refresh
remains available. Partial note counts are bounded relay observations, not a
complete history guarantee. Device account-switch retesting is still required.
Retained metadata does not establish current Lightning-provider/payment
permission or authority; payment/receipt workflows are unchanged.

## Retained boundaries

No changes to Messages, explicit Amber Load/decryption consent, signer
permissions, Home manual Connect, Notifications, wallet/NWC/storage/journal,
receipt verification or cryptographic algorithms/validation. No schemas,
credentials, accounts, keyrings or installed app data are changed. No rebuild,
install, remote-provider lookup, real payment or public release is executed by
this patch. The existing no-spend and explicit receipt-check gates remain.

Missing per-note request-key placeholders/subtotal on an unchecked note is
expected: merely scrolling/opening a receipt notice does not verify zaps. Do not
turn on automatic receipt checks, fetch human photos or make a payment to fill
that display. The stack is not a profile-wide badge or verified-human count.

## Validation and next gate

Validation results are recorded in the separately delivered apply guide. Full
local analyzer/Flutter/Python summaries and clean source status are required
before the next commit. Builds/device retests and the remaining release/device
acceptance review remain separate checkpoints; this patch does not mark them
complete or authorize a production-spending/signing transition.
