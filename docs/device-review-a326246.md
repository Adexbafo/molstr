# Device-review candidate after a326246

This is an incremental, uncommitted field-test candidate. No release/merge is
implied. Android/Linux launcher integration, Saved/Pin fixes and relay import
from a326246 remain intact; the reported relay-import concern was resolved on
recheck, so this slice does not change its behavior.

## Note controls

Kind-1 note cards use one header **More note actions** menu in place of the
standalone copy-author button. It contains private bookmark/remove, open the
note on njump.me, copy author npub, and public pin/unpin for the author's own
notes only. These secondary actions are removed from the footer. Reply, repost,
quote, like, Lightning zap, accessible icon-only Verify zaps and Monero remain.
The existing long-press copy/inspection menu remains available.

Lists remain account-scoped. This is a presentation change, not a list migration,
list reset, automatic publication, or change to bookmark privacy.

## Original-note navigation

Thread & Interactions uses a NestedScrollView. Show original note resets both
the active inner interaction scroll position(s) and the outer header position.
It does not bypass content-warning or moderation gates. A regression test scrolls
both positions and checks that the original card returns into view.

## Discover

The previous ten-second UI timer covered both relay I/O and pure-Dart signature
verification of a potentially large sample. The screenshots prove that this
deadline expired, not which relay or device phase caused the delay.

A dedicated sampling query now:

- uses up to the first 12 configured relays, requesting at most 24 notes each;
- stops retaining events from each subscription at 24 even if it ignores limits;
- interleaves relay results and deduplicates exact signed copies before spending
  **at most 48 signature checks**, including invalid candidates;
- verifies all displayed events; it never treats a matching event ID as proof;
- keeps generic feed, list, lookup and payment queries on their existing path;
- allows a 30-second UI deadline, or 60 seconds when Tor routing is active, to
  accommodate relay timeouts plus bounded verification;
- preserves activation/re-entry retry, stale-generation rejection and manual
  Refresh without a background retry loop.

This is a small observed sample, **not global Nostr trends**. Hostile or quiet
relays can still produce an empty sample. Device/network success is not proven
by local tests. Debug logging reports only aggregate responding/received/verified
counts and elapsed milliseconds (`MolStr: Trending sample ...`), not note bodies
or account keys. Relay-health green dots describe separate probes and do not
prove that a content query and verification have completed.

## Messages: emoji and encrypted files

Images (JPEG, PNG, GIF, WebP) and videos (MP4, WebM, MOV) can be selected with the
file picker, with a **20 MiB plaintext limit per attachment**. Audio/voice notes
remain deferred. A small local emoji picker inserts Unicode into the text draft.

Files are sent separately from text. Attachment selection with existing text
asks the user to send the text first; there is no silent draft replacement.

The upload dialog requires confirmation and allows choosing the Blossom host.
A fresh AES-256-GCM key and 12-byte nonce are generated for every file using the
`cryptography` package. Only ciphertext followed by its 16-byte authentication
tag is uploaded as `application/octet-stream`. The original filename is not
sent. The encrypted file SHA-256 and optional original hash are checked on
receipt. Unsupported algorithms, unsafe endpoints, malformed/duplicate metadata,
and out-of-bound downloads fail closed.

The URL, MIME type, key, nonce and integrity metadata travel inside a sealed,
gift-wrapped **NIP-17 kind-15 file message**, not a public note or public URL
fragment. Sender self-copies use the same authenticated message metadata.

Privacy limits:

- The file host can still see the upload's authorization identity, IP (or Tor
  egress), timing and ciphertext size. Encryption is not anonymity.
- Blossom upload authorization requires an additional signer approval where
  the signer has not granted permission.
- Removing a draft does not delete the already-uploaded encrypted blob. No
  automatic delete or plaintext/public-upload fallback is attempted.
- Displaying a file message does not download it. Download & decrypt is explicit,
  bounded, follows existing network/Tor policy, and verifies integrity before
  exposing plaintext. The host can observe a download.
- Images can be previewed in memory after that action. Videos are downloaded,
  decrypted and explicitly saved for playback; **no inline video player** is
  included in this slice.
- Saving requires a second confirmation: the exported plaintext file can be
  accessed by other apps/backups. Nothing auto-saves decrypted files to disk.
- Other clients must support kind-15 file messages. Cross-client/device testing
  and security review are still required; this is not an audit or release claim.

Protocol reference: https://github.com/nostr-protocol/nips/blob/master/17.md

## Signer prompts

Amber retains its permission-aware non-prompting path, plaintext/message cache
and foreground-prompt cooldown. Bunker/remote signers now also wait for explicit
Load messages/Refresh rather than automatically decrypting on inbox entry,
live activity, chat entry or after sending. Each explicit remote load opens at
most one uncached wrap (up to two NIP-44 decrypt operations). Results are cached
in memory with account/credential scoping and bounded cache entry counts.
Rejection stops that load; no permission is auto-granted.

Sending to one partner still requires encrypting/signing separate seals for the
partner and self-copy: **two signer encrypt operations and two seal signatures**.
The ephemeral outer gift wraps are handled locally. Depending on remembered
permissions, a signer can legitimately show several approvals. This patch does
not promise one approval or remove recoverable self-copies to hide prompts.
No external signer key is imported or exported for this purpose.

## Articles

Rich Markdown supports emphasis, lists, quotes, code and links. Existing preview
character/block limits, literal fenced code, folded/inert HTML and original
signed source remain. Markdown images are always replaced with a placeholder,
including reference/data/file images. Links accept only the existing safe URL
policy and require confirmation before opening an external browser, with an
explicit warning that MolStr's Tor setting does not protect that browser.

`flutter_markdown_plus` is pinned to 1.0.7; its `markdown` dependency is locked.
`cryptography` 2.9.0 was already transitive and is now declared directly without
a version change. No unrelated dependency upgrades were made.

## Validation and remaining gates

- 106 focused tests passed in one run, including new crypto/transport/metadata,
  overflow menu, nested-scroll, prompt-limiting, Markdown and Discover tests.
- Four additional relay-security/Tor-routing tests passed; the three overflow
  menu tests were also repeated, including a 320px menu check.
- Full local suite, full application analysis, Android/Linux builds and real
  picker/upload/signer/cross-client behavior must be validated by the maintainer.
- Preserve the draft feature PR targeting develop; no merge, tag, publishing,
  journal deletion, application-data reset or payment retry is part of this work.
