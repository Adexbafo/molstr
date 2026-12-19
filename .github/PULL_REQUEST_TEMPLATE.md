## Purpose

Describe the change and link its test/issue record. Do not attach private keys,
keystores, passwords, signer connection secrets or app-data files.

## Branch and distribution intent

- [ ] Base is `develop` for feature/hardening work; or this is an explicitly approved release/hotfix PR into `main`.
- [ ] If targeting `main`, approval, release scope and back-merge/version/tag plan are documented. No unfinished feature promotion merely to fix an installer.
- [ ] Build mode, package ID and source commit are recorded separately. A release-mode candidate is not a published release.

## Validation

- [ ] Locked dependencies, analyzer and full Flutter suite completed; pass/skip counts and any unrun checks are stated.
- [ ] Relevant Python/packaging checks completed, where applicable.
- [ ] Android/Linux device, routing, signer and upgrade acceptance is recorded separately from automated tests.
- [ ] No new payment/badge paths enabled without their own review/authorization.

## Data and signing safety

- [ ] Legacy app data is preserved. No assumed migration, uninstall/data-clear instruction or retry of an uncertain payment.
- [ ] Debug/profile identities remain separate from stable release identity. No signing-key replacement/debug-key release workaround.
- [ ] Artifact checksums/certificate continuity and version-code progression reviewed if distribution is intended.

See `CONTRIBUTING.md` and `docs/development-release-workflow.md` in the repository.
