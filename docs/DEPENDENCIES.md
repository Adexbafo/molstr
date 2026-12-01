# Dependency audit — Group E5 (security hardening)

Audit date: 2026-12-01 · Flutter 3.50.1 stable · Dart 3.14.0 · `pubspec.lock` committed (exact resolution).

## Direct dependencies (pinned set, from `pubspec.yaml`)

| Package | Resolved | Latest | Role | Notes |
|---|---|---|---|---|
| `bip340` | 0.3.1 | = | Schnorr signing/verification | Crypto-critical; small surface (pulls `pointycastle`, `crypto`) |
| `crypto` | 3.0.8 | = | SHA-256 event IDs | Dart-team maintained |
| `cupertino_icons` | 1.0.9 | 2.0.0 | Icons | Cosmetic; upgrade at leisure |
| `file_picker` | 11.0.3 | 13.4.1 | Key import / attachment picking | Major versions ahead; upgrade deliberately, retest pickers |
| `flutter_riverpod` | 3.5.0 | = | State management | — |
| `flutter_secure_storage` | 9.2.4 | 11.2.0 | Key storage (platform keystore/Keychain) | Security-critical; upgrade with dedicated testing |
| `flutter_svg` | 2.5.0 | 2.5.1 | Logo rendering | — |
| `go_router` | 14.8.1 | 18.1.5 | Routing | Currently only lightly used; candidate for removal rather than upgrade |
| `http` | 1.6.0 | = | HTTP (goes through Tor HttpOverrides) | — |
| `ndk` | 0.10.1 | = | Nostr primitives (NIP-44, bunker, bech32) | Rust-backed; pins its own toolchain (1.98.1); security-critical |
| `qr_flutter` | 4.1.0 | = | NWC / export QR codes | — |
| `share_plus` | 12.0.2 | 13.3.1 | Share sheet | — |
| `shared_preferences` | 2.5.6 | = | Non-sensitive settings only | Never store keys here (enforced by review) |
| `socks5_proxy` | 2.1.2 | = | Tor SOCKS5 client | Security-critical; minimal dep tree |
| `url_launcher` | 6.3.3 | = | External links | — |
| `web_socket_channel` | 3.0.3 | = | Relay transport | Security-critical |

Dev: `flutter_lints` 5.0.0 (6.0.0 available), `flutter_launcher_icons` 0.14.4, `flutter_test`.

## Upgrade posture

- **Security-critical packages** (`bip340`, `flutter_secure_storage`, `ndk`, `socks5_proxy`, `web_socket_channel`, `crypto`): upgrade in dedicated commits with the full test suite plus manual signer/relay smoke tests. Never bundled with feature work.
- **Known-major-behind packages** (`file_picker`, `go_router`, `flutter_secure_storage`, `share_plus`, `cupertino_icons`, `flutter_lints`): planned upgrades tracked here; each major bump gets its own review because they can change platform-channel behavior.
- **Advisory check**: run `dart pub outdated` and review each direct dep's changelog at upgrade time. pub.dev has no offline advisory database; this file is the audit record. No currently pinned version has a known published vulnerability advisory as of the audit date.
- The full resolved tree snapshot is committed as `docs/dependency_tree.txt` (regenerate with `flutter pub deps --style=compact`).

## Supply-chain notes

- `ndk` compiles Rust via `flutter_rust_bridge` at build time — builds require a Rust toolchain; treat toolchain version bumps in `ndk` updates as security-relevant.
- No git dependencies, no path dependencies, no dependency overrides: everything resolves from pub.dev.
- `pubspec.lock` is committed for the app; CI and contributors get identical trees.
