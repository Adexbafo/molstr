# Restore-to-shell handoff: bounded Android acceptance checkpoint

## Status and evidence boundary

**The bounded Android restore → immediate shell handoff → controlled app-process restart slice is complete on the tested x86_64 emulator candidate.** This records owner-run results and owner UI observations, not an independent security audit, reproducible-build attestation, signing-capability proof or release approval.

The implementation was already pushed and merged through [PR #4](https://github.com/Adexbafo/molstr/pull/4). This checkpoint changes documentation only. No implementation, version, dependency, signing configuration, permission, storage schema, backup format or cryptographic code is changed by this document.

## Exact source and candidate

| Item | Recorded value |
| --- | --- |
| Integrated `develop` merge | `fdf0299cc4aa731267e36efa7fd0bc6b8048287a` |
| Integrated tree | `f41b04b47ef244f5a940ba9793f536caeedcee85` |
| Reviewed feature commit | `d657b952a2c9a87f7ba8756cfb9d0f9dcd423508` |
| Previous integrated parent | `5fe8f1441feb7eecae71947a51d6261455cb2ad2` |
| Retained implementation branch | `fix/restore-shell-handoff` |
| Version | `0.1.1+101` |
| Android release package | `com.rizful.molstr` |
| Android APK SHA-256 | `31591c292854b781cfe0b4fc5d1a756c7bfabfbca61321a11a448db5fdfc666d` |
| Established release-certificate SHA-256 | `9c51ef6e66b2f5f5c372e32130132b15ce1560abcce7b08238d914b21e86fa62` |
| Linux x86_64 release archive SHA-256 | `e2863813bb2803ae4030839bdad4a047362da0cebc3b659d9a9ec7e48a896a62` |

The merge parents and complete tree were checked against the validated feature source. All seven approved source/test after-hashes matched; the version remained unchanged. Later build/export completed on that exact merge using the existing signing configuration and preserving older generated/exported artifacts. Linux was packaged and statically inspected only; it was not installed or launched.

## Source validation and review

Owner execution completed:

- Full Flutter suite: **1,617 passed, 3 skipped**, no failures. This includes the six shell/callback-chain and navigation cases; these six are not additional to the full-suite count.
- Existing Python tool suite: **16 passed**.
- Full analyzer: **no issues found**.
- Exact corrected seven-path state, commit and remote push verified before integration.

The original shell-test navigation helper failed on an unbuilt lazy-list target. The helper was corrected to use scoped bounded scrolling and offstage-capable retained-shell inspection before the successful owner validation and feature commit. This was a test-helper correction, not a weakening of restore/import assertions.

Automated code review on `d657b95` completed with no reported findings or unresolved findings. At the recorded pre-merge API inspection there were zero formal review records, zero inline review comments, and zero check runs/status results. Do not relabel the automated-review comment as a formal approval, a CI pass or a security audit. Owner-run validation is the test evidence recorded here.

## Android runtime results

### 1. Existing populated restore target: update preservation

Target: `MolStr_Restore_101`.

- Guarded same-signature update from the previously pinned APK to the APK above succeeded without uninstall, data clear, downgrade or grant-all flags.
- Old and new installed base-APK hashes/signatures and version were verified.
- Android reported a successful activity launch with `LaunchState: COLD`. That activity result alone was not treated as proof of a controlled process restart.
- Owner confirmed the existing restored identity loaded without Switch/Load, the full public npub matched the independent saved record, and the UI was responsive with expected appearance/settings.

This supports the observed identity/settings preservation slice; it does not assert preservation of every possible app record or full-app migration.

### 2. Fresh empty target: one offline restore and immediate handoff

Target: `MolStr_Handoff_101`, distinct from all existing populated environments.

- Created using the already-installed Pixel 7 profile and Android 36.1 Google APIs Play Store x86_64 image, with 2 GiB RAM and a 10G data partition. No existing AVD was wiped, reused or recreated as an empty target.
- After initial system boot, airplane mode was enabled and Wi-Fi disabled on this new empty target only. Offline state was verified before app installation and before recovery material transfer, with repeated checks through setup.
- The exact APK was freshly installed and its installed base-APK hash/version verified.
- Only the retained disposable recovery pair was transferred locally to a new destination folder, with file type/size/hash checks and unchanged retained local bytes. No recovery contents or real identities were uploaded.
- Owner entered via Skip rather than creating another identity, performed the one approved public-review restore, and reported that the process worked flawlessly and the same expected npub was restored.
- The prescribed observation path was normal Back out of Restore and Backup, then Profile, without depending on Done, Switch or Load. **Immediate handoff is accepted on the operator report in that procedural context.** Public-review/Profile screenshots support the visible result but do not independently instrument the navigation sequence or callback invocation.

The target is now populated. Do not restore into it again or clear data to bypass the empty-store guard.

### 3. Controlled app-process stop/relaunch

Target: the same populated `MolStr_Handoff_101`, with the exact APK and offline state rechecked.

The guarded runner reported:

```text
APP PROCESS RESTART VERIFIED — UI CHECK PENDING
AVD: MolStr_Handoff_101
Old PID: 3323
New PID: 6910
```

It issued one scoped app force-stop, confirmed the old main process was absent before relaunch, then issued one explicit MainActivity launch and verified a distinct new main PID. It did not restart the emulator, reinstall, restore again, change networking or access credentials.

After that terminal result, owner confirmed the same full public npub matched the saved record and the UI remained responsive in the prescribed no-Switch/no-Load observation. This closes the pending UI check for this bounded process-restart test.

The public-identity match is not evidence of a private signing operation; none was performed or authorized by this slice.

## Evidence retained privately

Owner-local evidence remains preserved; raw logs, screenshots, APKs, AVD disks, recovery files and app-private data are not included in this documentation commit. Relevant evidence-directory basenames include:

- Build batch: `MolStr-0.1.1+101-fdf0299cc4aa-20261227T114616Z-f300we3b` (build receipt/status, artifact metadata, manifests, signatures, native inventories and checksums).
- Populated-target update: `restore-shell-update-y2sck8p9` within that batch.
- Fresh-target setup: `MolStr-handoff-runtime-sno0r1nq` (`setup-result.json`).
- Controlled restart: `MolStr-handoff-process-restart-cgi30jcu` (`before.json`, `relaunch.txt`, `restart-result.json`).

Early updater/setup attempts stopped at emulator readiness/running-process guards with all relevant mutation flags false; guarded continuations proceeded only after those states were resolved. No failed/partial restore was repeated to obtain this result.

Helper-package synthetic guard tests are packaging/automation evidence, not additional Android application-test passes or replacements for the runtime observations above.

## Preservation and remaining gates

Preserve both populated restore AVDs, the original candidate, Pixel_10, phone, all retained recovery copies/staging, prior artifacts, Linux installations/launchers/keyrings and local evidence. Do not repeat restore or restart just to collect more screenshots.

This checkpoint does **not** close or authorize:

- Configured-Wallet explicit-only runtime acceptance with controlled synthetic fixtures; no real payments or unsolicited live-wallet checks.
- Native ARM64 runtime evidence or public-distribution ABI compatibility. ARM64/x86_64 packaging was inspected; the known ARMv7 dependency-only libraries are not runnable ARMv7 support.
- Isolated Linux OS-user/session/keyring runtime acceptance. A second HOME directory alone is not sufficient isolation; the built Linux archive remains package-only.
- Signing-capability testing, external signer permission expansion, complete messages/settings/attachments/wallet/payment-record migration, or real-account recovery.
- Main integration, tags, final release artifacts or publication. These remain separately approved gates.

No extra source change, rebuild, installation, restore, app/emulator restart or publication is required merely to save this checkpoint.
