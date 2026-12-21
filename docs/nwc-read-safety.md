# Non-destructive NWC credential reads

Source-only increment based on `field-hardening-0.1.1` at
`526e4efb4f4195af2f1e2583c441a98280616443`.

## Problem

Previously, `NwcStore.load` deleted an account's saved URI if parsing failed.
A read can return an older snapshot: another `NwcStore` instance may save a
replacement while that read is pending. Deleting by account name after parsing
the old value could then remove the new connection. Even without a concurrent
save, opening the wallet page could silently remove malformed stored data and
bump the process-wide wallet credential generation.

`isConnected` separately treated any nonempty string as connected, even when
`load` would reject it. Neither method establishes wallet reachability or
permission to spend.

## Change

- `load` returns `null` for absent, empty or malformed configuration without
  writing, deleting, repairing, resetting or migrating it.
- `isConnected` delegates to that same read/parse path. It means only that a
  **locally parseable configuration** exists, not that a wallet is online,
  authenticated, authorized to pay, or has paid anything.
- A secure-storage read failure still propagates. It is not relabeled as a
  successful empty read. Only parser `FormatException` is handled as malformed
  configuration; unexpected errors are not silently treated as invalid data.
- Reads do not mutate credential-generation fences. Explicit save, encryption-
  mode save and disconnect continue to use the existing mutation fence.
- A fresh explicit reconnect can replace malformed data; an explicit disconnect
  can still remove its account's URI and mode. This patch does not add an
  automatic cleanup or repair path, nor authorize data clearing.

The existing wallet page treats `null` as no usable configuration and shows its
connection form. Merely opening it or cancelling an unverified reconnect does
not delete the old value. The existing explicit save path can replace it after
review, without changing another account's configuration.

## Tests

`test/nwc_store_read_safety_test.dart` has 19 local-storage tests covering:

- Nine malformed URI cases, missing/empty configuration, valid parsing and
  encryption-mode reads; no writes/deletes or generation changes from reads.
- Storage failures propagated without changing either account's stored data.
- Held malformed `load` and `isConnected` snapshots across a replacement save
  from a second store instance; the new URI/mode survive.
- A held malformed read across explicit disconnect; it does not repeat deletion
  or undo the explicit change.
- Explicit save/clear compatibility, account isolation and rejection of invalid
  replacement input without overwriting an existing connection.

`test/nwc_wallet_restore_safety_test.dart` adds two widget tests: malformed
restore is unusable but retained, and cancelling an unverified reconnect retains
it until explicit save. Mock storage and the existing read-only wallet hooks
are used; there is no live wallet or provider request. The normal parser,
secure-storage adapter and mutation fence are exercised, not bypassed.

## Limits and unchanged behavior

A read is still a snapshot, not an atomic guarantee that credentials remain
current. Callers must retain their existing account/wallet/routing generation
checks before sensitive actions. The follow-up
[NWC confirmation-context increment](nwc-confirmation-context.md) adds reviewed
connection/disconnection guards and process-wide serialization of explicit
writes. Secure storage still is not transactional, and reads remain snapshots.

URI acceptance rules, key/signature algorithms, encryption defaults, wallet
transport, payment coordinator, permanent attempt journal/continuity anchor,
no-retry rules and previous focus-expiry hardening are unchanged. No new
network requests, build, installation, migration, release or real payment are
part of this increment. No device acceptance is claimed.
