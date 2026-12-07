# MolStr

A lightweight, privacy-focused, decentralized Nostr client built with Flutter for Android, iOS, macOS, Linux, and Windows.

## Core Pillars

- **Decentralized & Censorship-Resistant:** User-controlled relays, zero middleman servers, no analytics/tracking.
- **Privacy-First:** Minimal metadata leakage. No 3rd-party tracker SDKs.
- **Tor SOCKS5 proxy:** Optional, disabled by default, for HTTP and WebSocket
  traffic. Run Tor separately (Orbot on Android, system Tor elsewhere); iOS
  support is deferred. If enabled and the proxy is unavailable, network
  connections fail instead of falling back to a direct connection.
- **Nostr Games Showcase:** Dedicated discovery hub for games built on Nostr (NIP-89 kind 31990) with direct developer zapping and tipping.
- **Payments:** Bitcoin Lightning zapping via Nostr Wallet Connect (NWC / NIP-47) + Monero tipping.
- **Multiple Signers:** Local keys, Android NIP-55 via Amber, and cross-platform
  NIP-46 bunkers. External signers keep private keys outside MolStr; bunker
  connection URLs and client session keys stay in OS secure storage. Removing
  one locally may not revoke access in the signer app.
- **Identity:** NIP-05 profile verification support.

## Support MolStr

MolStr is free and open source (MIT License). You can donate directly:

- **⚡ Lightning Address:** `MolStr@rizful.com`
- **🔒 Monero Address:** `47MejNNfkM939AbAsaNMWX3Scf87G5LzLPoFfaDsV8oiLhyj3CrMxGDebVKN6JLz38aJJjucDr9fBUZAMtVknmGPGUZM6LX`
- **Identity / NIP-05:** `MolStr@rizful.com`

## Development

```bash
flutter pub get
flutter run -d linux
flutter test
```

### Dependency audit (security hardening, Group E5)

Direct dependencies are pinned with caret ranges in `pubspec.yaml` and
resolved exactly in the committed `pubspec.lock`. See
`docs/DEPENDENCIES.md` for the audited set, upgrade posture, and the
dependency tree snapshot (`docs/dependency_tree.txt`). Re-run the audit
with `flutter pub outdated` and `flutter pub deps --style=compact`.

## License

MolStr is released under the [MIT License](LICENSE.md), copyright 2026
Adexbafo. The full license is also available offline in Settings → Help &
About → Licence. Third-party packages and bundled fonts may have their own
licenses. See the in-app **Third-party licences** screen for package notices
and the bundled font directories for their available notices.
