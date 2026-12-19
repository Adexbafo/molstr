<img src="branding/play_store_icon_512.png" alt="MolStr app icon" width="96">

# MolStr

A lightweight, privacy-focused Nostr client built with Flutter, currently
field-tested on Android and Linux. User-controlled relays, optional Tor routing,
and support for local keys and external signers. Other platform targets remain
in development.

- [Android and Linux launcher setup](docs/launcher-setup.md)
- [Repository About description](docs/repository-about.md)

## Development and release channels

**Feature/hardening branches → `develop`; approved releases → `main`.**
Android development installs are **MolStr Dev** (`com.rizful.molstr.debug`),
profile installs are **MolStr Profile** (`com.rizful.molstr.profile`), and the
stable release identity is **MolStr** (`com.rizful.molstr`). They use one codebase,
not separate copies of the app source. Build mode is not proof of source branch,
certificate trust, publication or migration.

The original pre-separation debug app may still occupy the stable package ID.
Keep it and its private data untouched; it does not become a release just by
renaming it or merging code. Migration/recovery and signing compatibility are
separate release gates. Never put private app data into this repository.

See [CONTRIBUTING](CONTRIBUTING.md), the canonical
[development/release workflow](docs/development-release-workflow.md), and
[Android build channels](docs/android-build-channels.md). No merge, public
release, private-data transfer or remote branch-protection configuration is
performed by these documents.

## Core Pillars

- **Decentralized & Censorship-Resistant:** User-controlled relays, zero middleman servers, no analytics/tracking.
- **Privacy-First:** Minimal metadata leakage. No 3rd-party tracker SDKs.
- **Tor SOCKS5 proxy:** Optional, disabled by default, for HTTP and WebSocket
  traffic. Run Tor separately (Orbot on Android, system Tor elsewhere); iOS
  support is deferred. If enabled and the proxy is unavailable, network
  connections fail instead of falling back to a direct connection.
- **Nostr Games Showcase:** Dedicated discovery hub for games built on Nostr (NIP-89 kind 31990).
- **Payments:** Lightning invoice handoff to an external wallet and Monero
  tipping, plus opt-in single-attempt guarded NWC zaps; see the boundaries below.
- **Multiple Signers:** Local keys, Android NIP-55 via Amber, and cross-platform
  NIP-46 bunkers. External signers keep private keys outside MolStr; bunker
  connection URLs and client session keys stay in OS secure storage. Removing
  one locally may not revoke access in the signer app.
- **Identity:** NIP-05 profile verification support.

## Current zap safety status

Receipt checks are now explicitly user initiated: **Verify zaps → Check
receipts now** on a note shows an expiring, authenticated provider-assertion
subtotal for that bounded relay snapshot. It is not independent settlement
proof, a global total or authorization for payment. Opening a sheet or scrolling
does not contact authors' Lightning providers. Conflicting payments are excluded;
refresh replaces rather than adds subtotals. Routing changes, cancellation,
backgrounding and authority expiry invalidate badges. Automatic zap totals and
zap notifications remain disabled, and the legacy unauthenticated receipt parser
still fails closed.

Connected-wallet zaps have a separate opt-in **Use guarded connected wallet
instead** flow, available before requesting an external invoice. Review checks
the native runtimes and permanent local journal, fetches the signed recipient
profile, then asks for explicit final confirmation of amount, address and wallet
service key. Account/wallet mutations (including A→B→A), route changes and stale
profiles fail closed. Only request-committed invoices can be paid automatically;
provider-proxied invoices remain manual external-wallet only. A journal reservation
precedes publication and is never cleared, including on success. No retries or
reset paths exist. An interrupted outcome may have paid: check the original wallet
history, not a new invoice or different wallet. **Wallet → Read-only wallet-zap
recovery** performs local lookup only. A found row is not proof of payment;
a missing row is not proof of non-payment. Full-device rollback is not detectable.
Physical-device release acceptance is still required.

For external-wallet invoices, MolStr uses `ZapProviderHttpsLookup` (pinned
public IPv4 and TLS hostname checks, no HTTP redirects, bounded uncompressed
responses, cooperative socket cancellation, and fail-closed active
`TorProxyService` SOCKS5 `RESOLVE`/`CONNECT` with signer and route continuity
rechecks across external signing). The strict `inspectOutgoingZapInvoice`
path binds exact signed request bytes for automatic-payment preflight, but is not
itself authorization to spend. Manual external-wallet display uses
`inspectExternalWalletZapInvoice` to verify mainnet, exact amount, expiry and the
native BOLT11 signature, and classify request-committed, provider-proxied and
standard LNURL tips. A proxied invoice with no exact request commitment requires
explicit acknowledgment before QR/copy/wallet handoff. No claim of request
commitment is made for that invoice. Signature validity authenticates neither
the human payee nor settlement. Handoff rechecks expiry, account and route; an
uncertain wallet launch is not automatically retried. Check wallet history before
requesting another invoice. See
[zap security status](docs/zap-security-status.md) for the limitations and
remaining release requirements.

## Experimental hybrid local-key backup

**Settings → Hybrid encrypted backup** uses Rust FFI ML-KEM-768 + X25519,
HKDF-SHA256 and AES-256-GCM. The encrypted `.molbak` and secret `.molkey`
recovery file are exported through separate explicit file dialogs. Keep the
recovery key offline and separate from the backup; anyone with both owns the
account. There is no password fallback. Test recovery from both exported files
before relying on them. External signer keys cannot be exported by MolStr.
The native diagnostics check a public Wycheproof known-answer vector, round-trip
recovery and tamper rejection. This new format and the ML-KEM implementation
are **not independently audited**; a passing self-test is not certification.
It does not upgrade Nostr, Lightning, NWC or NIP-44 to post-quantum cryptography.
See [quantum threat model and exact envelope format](docs/quantum-security.md).

## Support MolStr

MolStr is free and open source (MIT License). You can donate directly:

- **⚡ Lightning Address:** `molstrspt@rizful.com`
- **🔒 Monero Address:** `47MejNNfkM939AbAsaNMWX3Scf87G5LzLPoFfaDsV8oiLhyj3CrMxGDebVKN6JLz38aJJjucDr9fBUZAMtVknmGPGUZM6LX`
- **Identity / NIP-05:** `molstrspt@rizful.com`

## Development

Build prerequisites for the current `pubspec.lock` and native assets:

- Flutter `>= 3.47.0` and Dart `>= 3.13.0 < 4.0.0`
- Rust `1.98.1` via `rustup` (`packages/molstr_bolt11/rust/rust-toolchain.toml`,
  compiled with `--locked` against `Cargo.lock`; set `MOLSTR_CARGO_OFFLINE=1`
  for offline/sandboxed builds with pre-vendored crates)
- Runtime `libsqlite3.so.0` on Linux for SQLite tests. Android now declares an
  exact native SQLite AAR; APK packaging and on-device runtime checks remain
  release prerequisites before guarded connected-wallet spending is enabled.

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
