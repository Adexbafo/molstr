# MolStr

A lightweight, privacy-focused, decentralized Nostr client built with Flutter for Android, iOS, macOS, Linux, and Windows.

## Core Pillars

- **Decentralized & Censorship-Resistant:** User-controlled relays, zero middleman servers, no analytics/tracking.
- **Privacy-First:** Minimal metadata leakage. No 3rd-party tracker SDKs.
- **Tor SOCKS5 proxy:** Optional, disabled by default, for HTTP and WebSocket
  traffic. Run Tor separately (Orbot on Android, system Tor elsewhere); iOS
  support is deferred. If enabled and the proxy is unavailable, network
  connections fail instead of falling back to a direct connection.
- **Nostr Games Showcase:** Dedicated discovery hub for games built on Nostr (NIP-89 kind 31990).
- **Payments:** Lightning invoice handoff to an external wallet and Monero
  tipping. Connected-wallet zap payments are temporarily disabled; see below.
- **Multiple Signers:** Local keys, Android NIP-55 via Amber, and cross-platform
  NIP-46 bunkers. External signers keep private keys outside MolStr; bunker
  connection URLs and client session keys stay in OS secure storage. Removing
  one locally may not revoke access in the signer app.
- **Identity:** NIP-05 profile verification support.

## Current zap safety status

Zap receipt verification and connected-wallet zap payments are temporarily
disabled. Zap totals, senders and notifications are hidden rather than shown as
zero, and NWC wallet connections on the Wallet screen perform read-only status
and balance checks only. Experimental receipt-verification and NWC payment
coordinators are not connected to production displays or automatic payments.

For external-wallet invoices, MolStr uses `ZapProviderHttpsLookup` (pinned
public IPv4 and TLS hostname checks, no HTTP redirects, bounded uncompressed
responses, cooperative socket cancellation, and fail-closed active
`TorProxyService` SOCKS5 `RESOLVE`/`CONNECT` with signer and route continuity
rechecks across external signing) and `inspectOutgoingZapInvoice` (Bech32
checksum, Bitcoin mainnet `lnbc`, exact millisatoshi amount, expiry, SHA-256
`description_hash` commitment to the signed zap request bytes, and native
`molstr_bolt11` secp256k1 signature/parser validation). Neither TLS nor BOLT11
signature validity authenticates the human payee or proves settlement, and
profile/game Lightning addresses can still reflect unverified relay metadata.
Check the wallet's displayed amount and available recipient information before
paying, and check wallet history before retrying an uncertain payment. See
[zap security status](docs/zap-security-status.md) for the limitations and
remaining release requirements.

## Support MolStr

MolStr is free and open source (MIT License). You can donate directly:

- **⚡ Lightning Address:** `MolStr@rizful.com`
- **🔒 Monero Address:** `47MejNNfkM939AbAsaNMWX3Scf87G5LzLPoFfaDsV8oiLhyj3CrMxGDebVKN6JLz38aJJjucDr9fBUZAMtVknmGPGUZM6LX`
- **Identity / NIP-05:** `MolStr@rizful.com`

## Development

Build prerequisites for the current `pubspec.lock` and native assets:

- Flutter `>= 3.47.0` and Dart `>= 3.13.0 < 4.0.0`
- Rust `1.98.1` via `rustup` (`packages/molstr_bolt11/rust/rust-toolchain.toml`,
  compiled with `--locked` against `Cargo.lock`; set `MOLSTR_CARGO_OFFLINE=1`
  for offline/sandboxed builds with pre-vendored crates)
- Runtime `libsqlite3.so.0` on Linux for SQLite tests (Android APK bundling of
  `libsqlite3.so` via `sqlite3_flutter_libs` remains a separate prerequisite
  before SQLite-backed NWC journals can be enabled on Android)

```bash
flutter pub get
flutter run -d linux
flutter test
```

### Dependency audit (security hardening, Group E5)

Dependency constraints are declared in `pubspec.yaml`; `pubspec.lock` records
the resolved app dependencies. `molstr_bolt11` is a local path package with a
separately locked Rust dependency tree. See [dependency notes](docs/DEPENDENCIES.md)
for the historical audit, additions that still need review, and platform build
requirements. `flutter pub outdated` and `flutter pub deps --style=compact`
help inspect versions and the dependency tree; they do not replace an advisory
or security review.

## License

MolStr is released under the [MIT License](LICENSE.md), copyright 2026
Adexbafo. The full license is also available offline in Settings → Help &
About → Licence. Third-party packages and bundled fonts may have their own
licenses. See the in-app **Third-party licences** screen for package notices
and the bundled font directories for their available notices.
