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
not. Test a release-signed APK on a device before distribution. A debug-signed
beta and release-signed APK generally cannot update one another; an uninstall
may be necessary. Securely back up any necessary account keys and app data
before uninstalling. Never delete a user's only copy of their keys, and never
uninstall an on-device build holding unbacked-up Nostr keys or payment-journal
continuity state (`ZapNwcJournalContinuity`) merely to bypass a debug/release
signature mismatch.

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
- **`sqlite3` (`zap_sqlite_library.dart`):** `pubspec.yaml` currently declares
  `sqlite3: 2.9.4` without `sqlite3_flutter_libs`. On Linux, `zapSqlite` prefers
  a registered `sqlite3_flutter_libs` symbol and otherwise loads
  `libsqlite3.so.0` (falling back to `libsqlite3.so`). On Android, `zapSqlite`
  overrides `OperatingSystem.android` with `openAndroidSqliteBundled` so it only
  loads `libsqlite3.so` from the APK's verified native library namespace (and
  never guesses paths from `/proc/self/cmdline` or `/system/lib*`). Until
  `libsqlite3.so` is bundled into the Android APK (for example via a separately
  reviewed `sqlite3_flutter_libs` dependency addition), `probeZapSqliteRuntime()`
  will report `unavailable` on Android and SQLite-backed NWC journals remain
  disabled in production.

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

Zap receipt verification is temporarily unavailable: zap totals, senders and
zap notifications are suppressed, not asserted to be zero. Connected-wallet
zap payments are blocked pending the remaining safety, Android SQLite bundling,
and real-device integration checks; Wallet NWC connections perform read-only
status and balance checks only. External wallets may still be opened or sent a
copied invoice after `ZapProviderHttpsLookup` and `inspectOutgoingZapInvoice`
verify the callback transport, Bech32 checksum, Bitcoin mainnet network, exact
millisatoshi amount, expiry, SHA-256 `description_hash` request commitment, and
`molstr_bolt11` secp256k1 invoice signature. Those checks still do **not**
authenticate the human payee or prove settlement, and Lightning addresses from
relay metadata remain unauthenticated. Check the amount and any recipient
information in the external wallet before confirming, and check wallet history
before retrying an uncertain payment. A NIP-57 receipt, even after the planned
checks, is a provider assertion and not independent proof of settlement.
