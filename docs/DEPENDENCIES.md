# Dependency audit — Group E5 (security hardening)

Historical Group E5 audit date: 2026-12-01; recorded with Flutter 3.50.1 and
Dart 3.14.0. The table below is not a current security or vulnerability
assessment. Versions and “Latest” comparisons are historical.
The app's `pubspec.yaml` and `pubspec.lock` are the source of truth for Dart
constraints and resolutions; SDK changes or a new `flutter pub get` can
change the lockfile. Additions after the audit are listed separately below.

## Historical direct dependencies

Day 8 adds `package_info_plus` 10.2.2 for installed version/build metadata.
It was not part of the audit dated above; review it as part of release
preparation. Its minimums are Dart 3.10 and Flutter 3.38.1.

| Package | Resolved | Latest | Role | Notes |
|---|---|---|---|---|
| `bip340` | 0.3.1 | = | Schnorr signing/verification | Crypto-critical; small surface (pulls `pointycastle`, `crypto`) |
| `crypto` | 3.0.8 | = | SHA-256 event IDs | Dart-team maintained |
| `cupertino_icons` | 1.0.9 | 2.0.0 | Icons | Cosmetic; upgrade at leisure |
| `file_picker` | 13.4.1 | = | Key import / attachment picking | Upgraded 11→13 (2026-12-01): v11 silently skips its Kotlin compile under AGP 9 + builtInKotlin=false, breaking `flutter build apk` with 'cannot find symbol FilePickerPlugin' |
| `flutter_riverpod` | 3.5.0 | = | State management | — |
| `flutter_secure_storage` | 11.2.0 | = | Key storage (platform keystore/Keychain) | Upgraded 9→11 (2026-12-01) to unpin win32 5 alongside share_plus 13; storage fakes updated for AppleOptions; keys live in platform keystore and survive the upgrade |
| `flutter_svg` | 2.5.0 | 2.5.1 | Logo rendering | — |
| `go_router` | 14.8.1 | 18.1.5 | Routing | Currently only lightly used; candidate for removal rather than upgrade |
| `http` | 1.6.0 | = | HTTP (goes through Tor HttpOverrides) | — |
| `ndk` | 0.10.1 | = | Nostr primitives (NIP-44, bunker, bech32) | Rust-backed; pins its own toolchain (1.98.1); security-critical |
| `package_info_plus` | 10.2.2 | — | Installed app version and build number | Added after the audit above; platform package metadata |
| `qr_flutter` | 4.1.0 | = | NWC / export QR codes | — |
| `share_plus` | 13.3.1 | = | Share sheet | Upgraded 12→13 (2026-12-01), forced by win32 6 requirement of file_picker 13 |
| `shared_preferences` | 2.5.6 | = | Non-sensitive settings only | Never store keys here (enforced by review) |
| `socks5_proxy` | 2.1.2 | = | Tor SOCKS5 client | Security-critical; minimal dep tree |
| `url_launcher` | 6.3.3 | = | External links | — |
| `web_socket_channel` | 3.0.3 | = | Relay transport | Security-critical |

Dev: `flutter_lints` 5.0.0 (6.0.0 available), `flutter_launcher_icons` 0.14.4, `flutter_test`.

## Upgrade posture

- **Security-critical packages** (`bip340`, `flutter_secure_storage`, `ndk`, `socks5_proxy`, `web_socket_channel`, `crypto`): upgrade in dedicated commits with the full test suite plus manual signer/relay smoke tests. Never bundled with feature work.
- **Known-major-behind packages** (`go_router`, `cupertino_icons`, `flutter_lints`): planned upgrades tracked here; each major bump gets its own review because they can change platform-channel behavior.
- **2026-12-01 Android toolchain fix**: Flutter ≥3.47 ships AGP 9; with the template's `android.builtInKotlin=false`, plugins that neither apply KGP nor support built-in Kotlin (file_picker 11) fail to compile. file_picker/share_plus/flutter_secure_storage upgraded together; verified `flutter build apk --debug` path via analyzer+tests (KGP warnings for these two plugins are now gone).
- **Advisory check**: `flutter pub outdated` and changelogs help identify
  upgrades but are not vulnerability scanners. Review current Dart, Rust and
  native-library advisories separately before a release.
- `docs/dependency_tree.txt` may contain a placeholder or an older snapshot.
  After resolving dependencies with the intended Flutter SDK, regenerate it
  locally with `flutter pub deps --style=compact > docs/dependency_tree.tmp &&
  mv docs/dependency_tree.tmp docs/dependency_tree.txt`, then review both that
  file and `pubspec.lock` for unintended changes.

## Additions requiring review

| Dependency | Current declaration | Purpose and limitations |
|---|---|---|
| `sqlite3` | Exact `2.9.4` | Dart FFI binding for the isolated experimental replay store (`zap_sqlite_library.dart`). Linux loads `sqlite3_flutter_libs` if linked or `libsqlite3.so.0` (`>= 3.37.0`); Android uses `openAndroidSqliteBundled` (`libsqlite3.so` from APK `jniLibs` only, without `/proc/self/cmdline` path fallbacks) and fails closed via `probeZapSqliteRuntime()` until `libsqlite3.so` (e.g. `sqlite3_flutter_libs`) is bundled in a separately reviewed lockfile update. |
| `molstr_bolt11` | Local path `packages/molstr_bolt11` | Native Rust BOLT11 structural and secp256k1 signature verifier used by `inspectOutgoingZapInvoice` for external-wallet zaps (and tested via `probeBolt11NativeRuntime()`). Rust `lightning-invoice` is pinned to `=0.34.2`, toolchain `1.98.1` is pinned in `rust/rust-toolchain.toml`, and `hook/build.dart` enforces `Cargo.lock` (`--locked`, plus `--offline` when `MOLSTR_CARGO_OFFLINE=1` or `CARGO_NET_OFFLINE=true`). |
| `flutter_local_notifications` | `^22.3.3` | Notification integration; review current transitive dependencies and platform requirements. Zap notifications remain disabled. |

These additions were not covered by the historical audit above. Notice also that
while `pubspec.yaml` retains `sdk: ^3.5.0` to avoid unreviewed lockfile churn,
`pubspec.lock` and native-assets hooks (`hooks`, `code_assets`,
`package_info_plus`, `molstr_bolt11`) effectively require Dart `>= 3.13.0 < 4.0.0`
and Flutter `>= 3.47.0`. Review their licenses, advisories, update policies,
native builds and platform support before release. A dependency tree alone does
not establish security or reproducibility.

## Supply-chain notes

- `ndk` and the local BOLT11 package use Rust/native build tooling. The local
  package's `rust-toolchain.toml`, `Cargo.lock`, and `--locked` build hook pin
  its Rust dependency graph (`MOLSTR_CARGO_OFFLINE=1` enforces `--offline` in
  sandboxed builds); platform toolchains and native libraries are separate build
  inputs.
- `molstr_bolt11` is a local path dependency, so its tracked source and Cargo
  lockfile must be included with the app. Other dependencies and their sources
  should be reviewed from the actual resolved lockfiles rather than assumed.
- `pubspec.lock` records the app's resolved Dart packages. Reproducible builds
  also require matching SDKs, native toolchains, dependencies and platform
  inputs; the lockfile alone does not guarantee identical builds.
- Flathub manifests, Android `libsqlite3.so` APK bundling, and on-device native
  asset smoke verification (`probeBolt11NativeRuntime()` and
  `probeZapSqliteRuntime()`) remain release-gate prerequisites before enabling
  production SQLite NWC journals. See [zap security status](zap-security-status.md).

## Field-hardening additions (not covered by the historical audit)

- `path_provider: ^2.1.5` is now direct (locked 2.1.6, previously transitive),
  solely for the app-owned support directory for the permanent NWC journal.
- The existing Rust native asset adds exact `ml-kem 0.3.8` (zeroization),
  `x25519-dalek 2.0.1`, `aes-gcm 0.10.3`, `aes 0.8.4` (zeroization),
  `hkdf 0.12.4`, `sha2 0.10.9`, `getrandom 0.2.17`, `zeroize 1.8.2`.
  `rust/Cargo.lock` records all transitive versions/checksums. This new graph is
  not covered by the historical audit; release advisory/license review and
  independent review of the experimental format are still required.
- `ml-kem 0.2.3` was researched but **not shipped**. The integrated code uses
  the current seed-based 0.3 API, does not parse external expanded private keys,
  and never imports relay-supplied PQ public keys. Self-tests are not an audit.
- The public Wycheproof vector in `backup_kat.rs` is Apache-2.0 test data;
  its source JSON hash is recorded next to the bytes. It is not user data.
