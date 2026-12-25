# MolStr release signing and distribution

This guide contains no keys or passwords. Do not send them to anyone, put them
in chat, commit them, or reuse a Lightning wallet secret or Nostr private key.
The Nostr identity used for a Zapstore listing is **not** an Android APK signing
key. The APK signing key belongs to a Java keystore, kept separately.

## Android: create a separate app-signing key

On your own machine, with Java `keytool` installed, choose an appropriate secure
location outside the repository. For example (Linux/macOS shell):

```sh
umask 077
keytool -genkeypair -v \
  -keystore "$HOME/molstr-release-key.jks" \
  -storetype PKCS12 \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -alias molstr-release
```

Choose strong passwords at the prompts. `keytool` may use the same password for
the key and PKCS12 store; enter the actual values in the configuration below.
Answer the certificate identity prompts as appropriate. **Never overwrite or
regenerate an existing release keystore** to update an already published app:
Android normally requires updates to have a compatible signing identity.

Keep encrypted, tested offline backups of the keystore **and** its passwords in
separate secure locations, with a recovery plan. Losing the key can prevent
ordinary updates. For key rotation, plan and test Android signing lineage and
support for your target versions; do not simply replace the key.

## Configure a local release build

Create `android/key.properties` locally. The file is ignored by this repository;
verify that it is not tracked with `git status --ignored` and do not publish it.
Use your own **absolute** keystore path and real values; these are example fields,
not passwords to use:

```properties
storeFile=/absolute/path/outside/repository/molstr-release-key.jks
storePassword=YOUR_LOCAL_STORE_PASSWORD
keyAlias=molstr-release
keyPassword=YOUR_LOCAL_KEY_PASSWORD
```

Restrict access to the file (`chmod 600 android/key.properties` on Linux/macOS).
It is Java properties format: escape special characters as needed, including
backslashes; an absolute path avoids ambiguity. Do not enter credentials as
command-line arguments. Release packaging should fail if this configuration or
keystore is missing. Debug builds continue to use the usual debug signing key.
The release guard checks that required properties and the keystore file exist;
it does not verify the password or certificate. The build must complete and the
resulting APK certificate must still be checked below.

Build and verify locally using your installed Android SDK's `apksigner`:

```sh
flutter build apk --release
apksigner verify --verbose --print-certs build/app/outputs/flutter-apk/app-release.apk
keytool -list -v -keystore "$HOME/molstr-release-key.jks" -alias molstr-release
```

Compare the APK signing certificate's SHA-256 fingerprint with the certificate
from the keystore. The fingerprint is public; the keystore and passwords are
not. Test a release-signed APK on a device before distribution. New debug/profile builds have distinct package IDs and labels; see
[Android build channels](android-build-channels.md) for verified artifact export
and the **legacy-debug transition gate**. Do not use the debug key for release.
The existing legacy debug app may still occupy `com.rizful.molstr`; a differently
signed release cannot ordinarily replace it. Keep it and its data untouched.
Installing MolStr Dev creates a separate empty sandbox, not a migration.
Identity export/reimport is not a complete backup of chats, attachment keys,
settings or payment journals. Never uninstall an on-device build holding
unbacked-up keys or payment-journal continuity (`ZapNwcJournalContinuity`) merely
to bypass a signature mismatch. Full migration/restore and pending-payment
reconciliation require a separate verified procedure before any removal.

## Native assets and SQLite packaging

- **`molstr_bolt11` (Rust BOLT11 verifier):** Built as a Dart code asset via
  `packages/molstr_bolt11/hook/build.dart` (`native_toolchain_rust`) using the
  pinned Rust `1.98.1` toolchain (`rust-toolchain.toml`) and `Cargo.lock`
  (`--locked`). `hook/build.dart` fails closed if `rust/Cargo.lock` or
  `rust/rust-toolchain.toml` is missing, and honors `MOLSTR_CARGO_OFFLINE=1` (or
  `CARGO_NET_OFFLINE=true`) by adding `--offline` for air-gapped or Flathub
  builds. On Linux, `linux/CMakeLists.txt` installs `native_assets/linux/` into
  the bundle `lib/` directory (`$ORIGIN/lib`). Run `probeBolt11NativeRuntime()`
  in release smoke checks to confirm the native library loaded and passed
  positive, checksum-tampered, and high-S BOLT11 vectors.
- **Experimental hybrid backup:** The same native asset now exports ML-KEM-768 +
  X25519 / HKDF-SHA256 / AES-256-GCM entry points. Run
  `probeHybridBackupRuntime()` and cross-device file recovery before release.
  Diagnostics cover a public known-answer vector, round trip and tamper rejection,
  not an independent audit or FIPS certification. Keep the secret recovery file
  offline and separate. See `docs/quantum-security.md` for exact format/limitations.
- **`sqlite3` (`zap_sqlite_library.dart`):** Dart remains pinned to
  `sqlite3: 2.9.4`. Android now declares the exact Maven native AAR
  `eu.simonbinder:sqlite3-native-library:3.52.0`, which supplies
  `jni/{arm64-v8a,armeabi-v7a,x86_64}/libsqlite3.so`. No obsolete Flutter
  packaging plugin is added. The verified download's SHA-256 was
  `ff67b2bad158b93f660616d6cc1f8a73bfc6cb1e10dfdd9e682a05122571cb58`;
  this is a review reference, not an enforced Gradle dependency-verification rule.
  Before release, inspect each generated APK for its matching `libsqlite3.so`
  and run Security Runtime Diagnostics on physical devices. Source-level
  bundling is not proof that a particular APK loads successfully.
  Linux retains its existing system `libsqlite3.so.0` / `libsqlite3.so` fallback.
  Neither platform bypasses the native minimum-version and integrity probes.
  Guarded NWC requires separate explicit journal and payment confirmation;
  bundling alone is never authorization to enable spending.

## Zapstore

Zapstore uses a Nostr publisher identity to sign listing/claim metadata. The APK
is independently signed with the Android app-signing key above; the publisher
claim links the identity and APK certificate. Follow the currently installed
Zapstore publishing tool and [current publishing guide](https://zapstore.dev/help/publish)
for the interactive claim and listing process, and verify the certificate
fingerprint and package ID. Prefer an external signer rather than pasting an
`nsec` into a shell or shared system. Never use a wallet secret or Nostr key as
the Java keystore key. Keep both identities' recovery material secure.

## Flathub / Linux

This is separate from APK signing. Prepare and test a Flatpak manifest and
AppStream metadata, permissions, and reproducible source inputs; review the
[current requirements](https://docs.flathub.org/docs/for-app-authors/requirements)
and [submission process](https://docs.flathub.org/docs/for-app-authors/submission).
Because Flathub build sandboxes disable network access during compilation,
vendor all Dart and Rust crates ahead of time and set `MOLSTR_CARGO_OFFLINE=1`
(or `CARGO_NET_OFFLINE=true`) so `molstr_bolt11` compiles strictly offline with
`--locked --offline`, and ensure the target Freedesktop/GNOME runtime provides
`libsqlite3.so.0` (`>= 3.37.0`). Submit the manifest for review using Flathub's
process. Flathub builds and signs its distributed artifacts; your Android
keystore is not involved. This guide does not itself create a Flatpak manifest
or establish Flathub compliance.

## Current beta safety limitations

On-demand receipt verification is available only through **Verify zaps → Check
receipts now**. The expiring badge is an authenticated provider-assertion
subtotal, not independent settlement proof or a complete global total. Refresh
replaces snapshots rather than adding them. Automatic totals and zap
notifications remain disabled. Connected-wallet spending is opt-in through the
separate review sheet, with native probes, context fences, permanent journal and
final confirmation. Physical-device acceptance remains mandatory; merely bundling
SQLite is not authorization to spend.

External-wallet quotes use `ZapProviderHttpsLookup` and
`inspectExternalWalletZapInvoice`. The strict `inspectOutgoingZapInvoice` helper
also exists for request-committed outgoing preflight. Manual quotes classify
request-committed, provider-proxied and standard LNURL payments; a proxied invoice
without exact signed-request commitment is not exposed for handoff until the user
acknowledges that limitation. All exposed invoices require mainnet, exact amount,
expiry and native BOLT11 checks. Live handoff checks account and routing context
and removes stale QR data. No automatic payment retry is added. These checks do
not authenticate the human payee or prove settlement. Check the wallet amount,
recipient information and history; do not retry an uncertain payment blindly.

See `field-hardening-patch-status.md` for incomplete work and the precise
validation boundaries of the current source checkpoint.
