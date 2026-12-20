# MolStr development, candidate and release workflow

This is the repository policy. It does not claim that branch-protection rules,
merges, release tags, published releases, or phone data migration have happened.

## One codebase, distinct build/install identities

All hardening work stays in this repository. There is no second copy of the Dart
code to maintain for MolStr Dev. Build mode selects the Android development or
stable installation identity; a Git branch alone cannot select signing keys,
change an installed app, or grant release status.

| Source path | Purpose | Android build/install |
|---|---|---|
| Feature branch → PR into `develop` | New work and hardening | Normally debug: **MolStr Dev**, `com.rizful.molstr.debug` |
| `develop` | Integrated work still under test | Dev; profile only when needed: **MolStr Profile**, `com.rizful.molstr.profile` |
| Reviewed feature/develop release-mode candidate | Native release-mode acceptance before approval | Stable ID on a suitable clean test device/user only; not a public release |
| Approved release PR `develop` → `main`, then approved tag | Released source and distribution | Release: **MolStr**, `com.rizful.molstr`, established release signing identity |
| Hotfix branch from `main` | Approved released-version fix | Review into `main`, then bring the fix back into `develop`; no silent divergence |

`main` is reserved for approved released source; its existence or a branch name
is not proof that a public artifact was published. Until the first approved
release, treat all current artifacts as test/candidate builds. Never merge
unfinished hardening into main just to make an installer work. Current feature
work continues on `field-hardening-0.1.1` until its reviewed PR is approved.

## Visible Android identity

- Launcher labels and Help & About identify Dev / Profile / release build mode.
- The real app root also uses **MolStr Dev** / **MolStr Profile** in its title,
  main header, welcome heading and system-notification title.
- Development Android builds have a persistent **DEV** or **PROFILE** ribbon,
  including pushed routes and dialogs. Release-mode Android has no development
  ribbon. Onboarding states that Dev has separate local data and does not migrate
  or replace the existing MolStr installation.
- Linux naming and package/launcher policy remain unchanged. Build the complete
  bundle and update the launcher destination deliberately; a new build does not
  replace an older installed Linux bundle automatically.
- These runtime labels identify mode, not a verified source branch, certificate,
  app-store provenance, payment authority or successful migration. Confirm the
  actual APK with `tool/package_android_apk.py`, and record commit and checksums.

## What “move hardening to Dev” means

Use MolStr Dev for future development acceptance with disposable identities and
non-spending tests. Review and merge the **code changes** through develop so they
can eventually become an approved stable release. Do not copy private data into
GitHub, create a second source tree, or move files between app sandboxes manually.

Dev's bundled introduction, Help text, default relays, icons and the device's
system font appear even in a fresh install. They are not copied accounts/chats.
Local accounts, preferences, messages and payment journals remain private to the
installation that created them. Reimporting a local key or signing in with Amber
or a remote signer does not import complete app data, signer approvals or payment
attempt continuity. Using one identity in two apps does not share their journals.

## Legacy Android app: explicit transition gate

The original MolStr app on the test phone is **legacy debug-signed**, even though
its launcher label and package ID match the future stable app. Do not describe it
as a trusted release, and do not remove it to make the names look tidy.

1. Keep legacy MolStr and its data untouched while using MolStr Dev separately.
2. Inventory local-key, Amber and remote-signer accounts **without sharing keys,
   passwords or connection secrets**. Inventory local-only settings/messages,
   attachment keys and pending/unknown payment attempts separately.
3. Audit supported export/restore coverage. The existing hybrid/local-key backup
   is not a complete app-data migration. Android automatic backup remains
   disabled; do not assume it will recover anything after uninstall.
4. Verify recovery and complete supported data restoration on a disposable test
   install; verify external-signer authorization and payment-journal continuity
   without retrying an uncertain payment. Any unsupported state is a blocker.
5. Only after a separately approved migration/recovery procedure can replacement
   of the legacy install be considered. A differently signed release cannot
   normally update it in place. No debug-key-for-release workaround, signature
   bypass, raw sandbox copying, key rotation, uninstall or data clear is part of
   these channel/branding changes.

The eventual goal is **MolStr Dev for development** and **release-signed MolStr
from approved main/tagged source**. The original icon remaining on the phone is
not evidence that this goal has already been achieved.

## Pull request and repository settings checklist

Use the repository PR template and choose the base branch deliberately:

- Features/fixes in active development → `develop`.
- Approved release promotion → `main`, normally from `develop`.
- Release hotfix → `main` only with explicit approval and back-merge plan.
- Commit/push reviewed changes before rebuilding acceptance artifacts.
- Require review and the relevant analyzer/tests before merging; retain the
  partial-send, routing, signer, payment and upgrade matrices as release gates.
- Avoid force pushes, history resets, accidental merge commits and committing
  keystores, key.properties, passwords, private test fixtures or app data.

The owner should configure GitHub protection/rulesets for main and develop:
require PR review, block force-push/deletion, and require appropriate **existing**
CI status checks once configured. Configure any release publishing workflow with
explicit approvals and protected secrets. These written checklists/templates do
not enforce GitHub rules or create a CI/publishing workflow. No remote repository
settings or merges are changed by applying this patch.

## Release checklist (requires explicit approval)

1. Complete code review, full suite/analyzer and Android/Linux device matrices,
   including unknown-outcome payment reconciliation and restore/upgrade testing.
2. Verify stable package ID, release certificate continuity and installed-artifact
   provenance. Keep debug signing isolated; back up established signing material
   securely, not in the repository or chat.
3. Assign a higher Android version code for the actual next distribution. The
   current same-version development sequence is not a future release policy.
4. Approve the release PR and main/tag process. Rebuild from the reviewed tagged
   source, export/verify actual artifacts, record SHA-256/certificate fingerprints,
   and publish only after explicit approval. A release-mode build on a feature
   branch is still a candidate, not authorization to publish.
5. Test a stable-to-stable, compatible-signature upgrade preserving disposable
   user data. Keep legacy-debug migration results separate from this test.
6. GitHub Linux packages/APK first; Zapstore integration after first distribution;
   Flathub later and Play Store when ready. Do not introduce background updates,
   automatic installs, or new payment/badge enablement as part of this workflow.

See [Android channels](android-build-channels.md),
[release signing](release-signing.md), and [launcher setup](launcher-setup.md).


## Linux development identity and shared storage

Linux debug/profile builds use **MolStr Dev / MolStr Profile** in the in-app
identity, development ribbon, notification title and Help & About. Release mode
uses MolStr. About separates the runtime build label from actual platform
app-name/package metadata, which may remain `molstr` on Linux. The native
window title, desktop-menu entry, executable name and GTK application ID remain
unchanged in this increment.

**This is branding, not a Linux installation channel.** All Linux modes still
share the same user's MolStr preferences, keyring and application-data namespace.
Onboarding/About explicitly warn of this for development builds. Android keeps
its existing separate debug/profile package/data policy. No namespace migration,
keyring rename, launcher replacement, release signing change or automatic data
reset is part of this source patch. A separate bundle path alone does not isolate
Linux data. Use a separate full OS test-user session/VM for isolation, or record
an explicitly accepted in-place test on disposable data.

Device observations at the preceding baseline are recorded in
`device-checkpoint-2539b79.md`; they are user-reported acceptance, not security
audit or source/binary attestation. New source changes need new validation and
a later approved build before they can appear in installed applications.
