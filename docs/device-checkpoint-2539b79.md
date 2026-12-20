# Device checkpoint — 2539b79

Baseline: `2539b79cecbefa32069c0bb270baee8411d9acd0`,
branch `field-hardening-0.1.1`. User full Flutter suite: 1,182 passed / 3 skipped.

The user reports comprehensive Android and Linux testing with no regressions.
Both local debug builds succeeded. Android was updated as MolStr Dev; Linux
was launched via an updated desktop launcher using the existing disposable
Linux test profile. This was not a clean-profile Linux isolation test.
The user also reports a Linux Mint system upgrade with files intact; the exact
OS version, upgrade path and recovery/signing backups were not independently
verified by the assistant.

## Visible screenshot evidence

- Android MolStr Dev name and DEV ribbon; Linux About reports 0.1.1 build 101,
  Debug, with platform metadata `molstr` rather than an Android package ID.
- Monero's separate external-wallet confirmation, full address and 0.01 XMR;
  rejection of an amount exceeding supported fractional precision, with
  payment-link and wallet-launch actions unavailable.
- Lightning's separate confirmation on both platforms, recipient/amount/note
  and full invoice; request-committed and provider-proxied warning variants.
- Post-handoff terminal notices on both platforms and Android's handler chooser.
  The chooser listing multiple applications does not establish handler
  compatibility or successful wallet parsing. Opening is not payment proof.
- An Android expired/changed-context notice; optional receipt-check privacy
  notice. These images do not establish which timing transition caused expiry,
  that receipt checks completed, or that settlement occurred.
- Feed, Discover and thread pages; text and attachment messages on Android and
  a rendered attachment preview on Linux. Screenshots alone do not establish
  byte-for-byte media integrity, both-direction video playback, every
  cancellation path, or all device race cases.

No payment is independently confirmed or inferred. The receipt/privacy notices
and existing signature labels are not an independent security audit. The user
report is the broader device-acceptance statement; screenshot-visible behavior
is a narrower evidence set.

## Follow-up source increment

Linux's Android-only development naming is corrected in the in-app identity,
onboarding, ribbon, notification title and Help & About. Linux still shares
its existing application data and keyring; metadata, native window/menu name,
application ID, launcher paths and migration policy are not renamed or reset.

The separate connected-wallet review now retires consent when its target,
identity/relay/routing services or relay list changes. The reviewed intent is
captured across asynchronous preparation. Existing coordinator/journal rules
still govern any payment work already started; retiring a sheet is not an undo
operation, fresh spending permission, or proof that a sent request was unpaid.

This follow-up requires its own source validation and later device acceptance.
The previous installed binaries do not gain the changes merely by applying a
source patch.
