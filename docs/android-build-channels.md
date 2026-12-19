# Android build channels and the legacy-debug transition

See the canonical [development/release workflow](development-release-workflow.md)
for feature → develop → approved main/tag policy. It separates code promotion,
Android build mode/signing and local-data migration; none implies the others.

## Fixed installation identities

| Build mode | Application ID | Launcher label | Signing |
|---|---|---|---|
| Debug | `com.rizful.molstr.debug` | MolStr Dev | Local Android debug key |
| Profile | `com.rizful.molstr.profile` | MolStr Profile | Flutter profile/development signing; verify the APK certificate |
| Release | `com.rizful.molstr` | MolStr | Configured release key; missing configuration fails packaging |

The Kotlin namespace/activity and Dart method-channel names stay
`com.rizful.molstr`. They are not the installation ID and must not be renamed
with the debug suffix. The manifest names the activity explicitly to avoid
relative-name ambiguity. Existing signer, network and backup restrictions are
unchanged. Amber treats a development package as a different caller: reauthorize
only deliberately; a saved permission from the legacy app is not transferred.

The Android app header, welcome title and system notification title use the
channel name; the root shows a DEV/PROFILE ribbon on Android development builds,
including pushed routes and dialogs. These visible markers do not migrate data.
Linux naming/install policy stays unchanged.

Help & About shows installed version/build, runtime mode, application name and
package ID. These identify the installed channel, **not** the signing certificate
or source commit. The artifact helper below records those separately. No updater
or release-tag behavior changes here.

### Critical existing-install limitation

The debug APK installed before this change used **`com.rizful.molstr`**. It already
occupies the release package ID in that Android user. Changing future debug IDs
cannot rename that installed app, share its sandbox with MolStr Dev, or make a
differently signed release APK overwrite it.

- Keep the existing legacy MolStr app and its data untouched.
- MolStr Dev installs **alongside it as a new, empty app**. Empty identities,
  relays/settings and chats are expected; this is not deletion of legacy data.
- Do not uninstall/clear the legacy app, regenerate keys, disable signature
  checks, use a debug key for release, or copy raw private app directories.
- Automated Android backup remains disabled. Do not assume reinstall, Google
  backup, key export, or identity reimport restores all settings/messages,
  attachment keys, signer approvals, or payment-journal continuity.
- Test development with disposable identities and **no spending**. Logging into
  the same identity in two sandboxes does not share payment attempt journals;
  never retry uncertain payments from another installation.
- Release installation in that same Android user remains blocked if certificates
  conflict. Test release on a spare device or an explicitly provisioned separate
  Android user/profile where supported. Do not remove the existing app to make
  room. Separate-user testing is not migration acceptance.

**Migration is an open release gate**, not implemented by this patch. Before
considering any removal, inventory local secrets/settings/chats/attachments,
verify complete supported backup and restore on a disposable installation,
reconcile every pending/unknown payment, and review journal continuity/replay
protections. Identity-key recovery alone is not full app-data recovery. Actual
migration/removal requires a separate approved procedure.

## Build, inspect, export

First commit and push reviewed changes on the feature branch; do not merge or tag
merely to build. Use `flutter pub get --enforce-lockfile`, `flutter analyze`, the
Flutter suite, and `python3 -m unittest discover -s tool -p test_package_android_apk.py`.

```fish
/home/adexmakai/development/flutter/bin/flutter build apk --debug
/home/adexmakai/development/flutter/bin/flutter build apk --profile
/home/adexmakai/development/flutter/bin/flutter build apk --release
```

Run individually and stop on failure. Preserve the existing release keystore and
certificate. `main` versus `develop` is Git policy, not Android signing or install
identity. Feature PRs target `develop`; approved release/tag builds come from
`main`. Keep stable signing identity across all distributed release APK updates;
any Play App Signing plan must account for cross-channel signing compatibility
before enrollment/distribution. Do not silently rotate/recreate keys.

The patch keeps `0.1.1+101`. Before actual distribution, assign a monotonically
increasing Android build number for the next release and verify it against the
last distributed artifact. Same-version test APKs are distinguished by channel,
commit and checksum, not the version display alone.

### Artifact verification helper

Requires Python 3, Android SDK **Command-line Tools** (`apkanalyzer`) and
**Build-Tools** (`apksigner`). Put their `bin` directories on PATH, or pass the
exact executable paths with `--apkanalyzer /path/to/apkanalyzer` and
`--apksigner /path/to/apksigner`. If unavailable, stop rather than guessing
artifact identity. No keystore/password input is accepted by the helper.

For debug, after a clean commit and fresh successful build:

```fish
python3 tool/package_android_apk.py --mode debug \
    --apk build/app/outputs/flutter-apk/app-debug.apk \
    --output-dir "$HOME/Downloads/MolStr-artifacts"
```

For profile use `--mode profile` with `app-profile.apk`.
For release use the public SHA-256 fingerprint you independently recorded from
the established release keystore (see release-signing.md), **not a fingerprint
copied from the APK merely to make the check pass**:

```text
python3 tool/package_android_apk.py --mode release --apk build/app/outputs/flutter-apk/app-release.apk --output-dir <your-output-directory> --expected-cert-sha256 <your-independently-recorded-release-certificate-SHA256>
```

The helper checks a private snapshot with Android SDK tools: resolved package ID,
launcher label, version/build bounds, debuggable flag, successful APK signature
verification, exactly one signer, and release certificate pin. It rejects an
Android Debug certificate subject for release even if the provided pin matches.
It does not replace Gradle's release-signing guard, prove source-to-APK provenance
or reproducibility, establish certificate rotation lineage, query an installed
phone, or guarantee installation/upgrade compatibility. Dirty checkouts and
existing export directories fail closed. A stale pre-change debug APK fails the
new package-ID requirement; rebuild rather than relabelling the APK.

Each immutable, uniquely named export folder contains:

- `MolStr-<version>+<build>-<mode>-<commit12>-<apkHash12>.apk`
- `artifact.json`: package/channel, source-checkout commit, certificate fingerprint,
  APK SHA-256 and the source-attestation limitation.
- `SHA256SUMS`: verify after transfer where supported. Filenames alone are not
  authenticity evidence. Transfer only the APK/public metadata, never signing
  keys, key.properties, private backups or app data.

## Device acceptance before release

1. Keep legacy app installed. Install the verified debug APK: **MolStr Dev** appears
   separately, opens with empty app data, and does not change legacy data.
2. Verify Help & About: Debug / MolStr Dev / `com.rizful.molstr.debug`.
3. Test signer permission prompts with a disposable identity; verify native
   channels work (system fonts/security diagnostics/Amber where applicable).
4. Rebuild/update Dev using the same local debug key: disposable Dev settings
   persist; legacy app remains untouched. No automatic sign-in or payment.
5. Install profile separately where needed and check its ID/label. Do not mistake
   profile for a stable release or use it as an upgrade/migration bridge.
6. On a clean test device/user only, install verified release; check Release /
   MolStr / `com.rizful.molstr`, native runtime diagnostics and all existing safety
   gates. A second properly signed higher-build release must update in place and
   preserve disposable test data. This needs real device acceptance; fixture and
   static source tests do not establish Gradle output correctness.
7. A legacy debug-to-release signature conflict remains an expected unresolved
   migration condition, not a reason to uninstall or bypass verification.
