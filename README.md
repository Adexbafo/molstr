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
