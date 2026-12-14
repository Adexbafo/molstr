# Quantum threat model and experimental hybrid backup

## What is implemented — and what is not

Settings → **Hybrid encrypted backup** calls the bundled Rust native asset.
It generates an ML-KEM-768 + X25519 recovery envelope for exactly one 32-byte
local Nostr private key, with HKDF-SHA256 and AES-256-GCM. It exports the encrypted
backup and a separate random recovery key in two explicit OS file dialogs. The
recovery tool authenticates/decrypts exported files without displaying, importing,
switching accounts, transmitting or logging the recovered private key.

This is a new application-specific format, **not independently audited**, not an
interoperability standard, and not a claim that MolStr is quantum-safe. RustCrypto
`ml-kem` also explicitly disclaims an independent audit. Use experimental backup
only with an independently retained, securely stored existing recovery method.
Never destroy the only good key on the strength of a self-test.

## Threat model

- Nostr identities/event signatures use secp256k1 Schnorr. A sufficiently capable
  fault-tolerant quantum computer could recover signing keys from public keys and
  forge events. Public keys are public by design. Amber protects custody, not the
  mathematical assumption. No reliable practical break date can be promised.
- NIP-44 uses classical elliptic-curve agreement. Recorded messages can be exposed
  later if curve secrets become recoverable. This backup does not modify NIP-44,
  establish PQ messaging, or change Amber/bunker interoperability.
- Lightning, BOLT11, NWC, TLS and provider/relay authentication remain classical.
  A PQ backup neither authenticates a human payee nor proves payment settlement.
- AES uses a **256-bit** key. Idealized generic quantum search reduces that margin
  to roughly 128 bits. ML-KEM-768 targets NIST category 3, not “256-bit PQ security”.
  X25519 is classical. The whole application does not inherit any primitive's
  individual security label.
- A compromised OS, application process, unlocked vault, signer, file provider or
  stolen plaintext defeats this envelope. Crypto cannot fix theft before encryption
  or after authorized recovery. Public Nostr keys remain attackable independently
  of how well their backups are encrypted.

## Recovery model (not password encryption)

The `.molkey` file contains two independently OS-random secrets: a 64-byte ML-KEM
seed and a 32-byte X25519 secret. Neither is derived from a password, timestamp,
Nostr key, wallet URI or application PRNG. There is no password KDF or weak-password
fallback because no password is accepted. Anyone possessing **both files** owns
the recovered key. The recovery file must be stored offline and separately from
the encrypted `.molbak` file, preferably in a separately protected vault/removable
medium. Merely using different filenames in one cloud folder is not separation.
Loss of either required file means this backup cannot recover the account.

The PQ public key is derived locally from the newly generated seed; it is never
accepted from a relay, contact or other untrusted party. The independent X25519
public key is likewise locally derived. This is a local recovery construction,
not an authenticated sender/recipient messaging protocol or PQ identity binding.

## Fixed version-1 wire format

All lengths are exact; unknown versions, truncation and trailing bytes fail.
The backup is 1,220 bytes:

| Offset | Length | Meaning |
|---|---:|---|
| 0 | 8 | ASCII `MSTRBKP1` |
| 8 | 1,088 | FIPS-203 ML-KEM-768 ciphertext |
| 1,096 | 32 | Ephemeral X25519 public key |
| 1,128 | 32 | OS-random HKDF salt |
| 1,160 | 12 | OS-random AES-GCM nonce |
| 1,172 | 48 | AES-256-GCM ciphertext for 32-byte key plus 16-byte tag |

The complete first 1,172 bytes are AEAD associated data. Both KEM ciphertext and
classical ephemeral key, salt, nonce and version/magic are authenticated.
The AEAD key is HKDF-SHA256(salt, ML-KEM shared secret || X25519 shared secret),
expanded to 32 bytes with the exact UTF-8 info string:

`MolStr/hybrid-backup/v1/ML-KEM-768+X25519/AES-256-GCM`

No shared secret or AES key is stored in the encrypted backup. X25519
non-contributory/all-zero shared secrets are rejected. ML-KEM implicit rejection
produces the wrong AEAD key for modified ciphertext, then authentication fails.
Failures return no partial plaintext and there is no algorithm downgrade.

The recovery file is 104 bytes: ASCII `MSTRKEY1`, 64-byte ML-KEM seed, then
32-byte X25519 secret. Seed representation avoids untrusted expanded ML-KEM
private-key parsing. The recovery file is itself **unencrypted** and has no
independent integrity tag; certain clamped X25519 bits and the ML-KEM rejection
seed may change without affecting valid recovery. A successful decryption is not
proof that every recovery-file bit matches the original. Protect that file as a
secret, not as an innocuous backup attachment.

## Implementation and operational boundaries

- Pinned crates and Cargo.lock: `ml-kem = 0.3.8` with zeroization, X25519-dalek
  2.0.1, AES-GCM 0.10.3, AES 0.8.4 with expanded-key zeroization, HKDF 0.12.4,
  SHA-256 0.10.9 and OS `getrandom` 0.2.17. See Cargo.lock for transitive pins.
- Native FFI validates exact lengths/null pointers, catches unwinding panics,
  clears output buffers before work and never falls back to plaintext. The Dart
  caller uses disjoint owned buffers, wipes native secret buffers before freeing,
  and exposes mutable recovery/plaintext buffers with explicit disposal duties.
- Secret holders use Rust zeroization/RAII where supported. Dart strings, compiler
  temporaries, OS paging/crash dumps and file-picker/provider copies cannot be
  guaranteed erased. No secure-memory or hardware-isolation claim is made.
- No clipboard, share sheet, implicit file write, network request or logging is
  used by the backup page. Creating a backup requires explicit acknowledgment;
  the in-memory pair is round-trip checked before export. Saving the encrypted
  envelope precedes a separately confirmed recovery export. App backgrounding
  clears retained recovery material except during an explicitly requested OS
  file dialog. Account changes invalidate pending generation/export authority.
- Recovery input has a fixed-size bounded read, even if a file provider changes
  a file after the size check. Wrong-sized files and authentication failure are
  reported generically. Native keys are not imported automatically. Amber/bunker
  key material stays in the external signer and cannot be exported here.
- OS file providers can cache or upload selected files, including recovery files;
  choose offline storage deliberately. The app cannot enforce separate physical
  destinations or revoke copies saved/scanned elsewhere.

## Tests and diagnostics

Tools → Run Self-Test calls the same shipped Rust FFI. It verifies a public
Wycheproof ML-KEM-768 case (derived public-key SHA-256 and expected decapsulated
secret), round-trip envelope recovery and tag-tamper rejection. It fails closed
if native symbols are absent. This is **not** FIPS certification, entropy-source
certification, an independent audit, or a complete known-answer test suite.

Rust tests also mutate every one of the 1,220 envelope bytes, try a different
recovery key, reject malformed lengths/low-order X25519 keys, and check independent
OS-random exports differ. Dart tests exercise the actual native code asset and
its pointer/buffer wrapper. Widget tests check no key access at page opening,
external-signer refusal, separate consent/export steps, and background clearing.
Physical Android/desktop file-provider acceptance remains a release gate.

## Source references

- NIST FIPS 203: https://doi.org/10.6028/NIST.FIPS.203
- NIST transition guidance: https://csrc.nist.gov/projects/post-quantum-cryptography
- RustCrypto implementation and audit disclaimer:
  https://docs.rs/ml-kem/0.3.8/ml_kem/
- Public Wycheproof test case and source-file SHA-256 are recorded in
  `packages/molstr_bolt11/rust/src/backup_kat.rs`. The vector is public test data,
  never a production recovery key.

Before promoting this format beyond experimental use, obtain independent review
of the combiner, wire format, FFI/memory handling and recovery UX, pin a reviewed
implementation, test cross-platform recovery, and design any future version
migration without silently accepting weaker envelopes.
