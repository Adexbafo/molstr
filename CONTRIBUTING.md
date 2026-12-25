# Contributing to MolStr

Read the [development and release workflow](docs/development-release-workflow.md)
before changing code or producing artifacts. It is the canonical branch,
installation-channel and legacy-transition policy.

- Feature/hardening branches open PRs into **develop**, not main.
- **main** is reserved for explicitly approved release promotions/hotfixes.
- Android **MolStr Dev** is for development. Release-signed **MolStr** is for
  approved stable distribution. Build mode and source branch are different facts.
- Keep local app data, identities, signer/wallet secrets and keystores out of Git.
- Preserve the legacy debug installation until a separate verified migration plan
  is approved. This policy never authorizes uninstall, data clearing or retries of
  uncertain payments.
- Run locked dependency resolution, analyzer, relevant Python checks and the full
  Flutter suite. Commit/push before building acceptance artifacts. Record source
  commit, mode, package ID, APK certificate fingerprint and artifact SHA-256.
- Device acceptance, signing/upgrade continuity and payment safety review are
  required even when automated tests pass. Do not force-push or merge/release
  without approval.

The PR template is a review aid, not automated branch protection. The repository
owner must configure GitHub rulesets/required reviews/status checks separately.
