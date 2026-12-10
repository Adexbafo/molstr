# Zap safety: temporary fail-closed mitigation

This is not the planned final zap verification implementation. The current
receipt parser cannot authenticate a receipt against the recipient's Lightning
provider, establish a verified note/recipient binding, or validate the invoice.
Until those checks exist, `validateZapReceipt` returns null for every receipt.
The UI hides totals and senders, stops receipt watches, and filters zap
notifications. Missing data must not be read as a zero balance or proof that a
zap did not happen. Other interactions are unaffected.

Connected-wallet zaps remain disabled because preliminary invoice checks alone
are not sufficient for automatic payment. Before presenting an external-wallet
invoice, MolStr now checks the Bech32 checksum, exact millisatoshi amount,
expiry and the description-hash commitment to the exact signed zap request.
These checks do not verify the invoice signature or authenticate the payee.
Providers that omit the description hash or encode an amount differently from
the requested exact millisatoshi amount will fail closed, even if they might
otherwise be compatible. Verify the amount and whatever recipient information
the wallet can actually display. A Lightning invoice may not provide an
independently verifiable human-readable recipient. Do not pay if uncertain.
Check the wallet for status before any retry.

An isolated receipt-envelope checker now verifies Nostr signatures, the note
author/recipient and target tags, and a supplied expected provider key. It is
not used for displays or payments: the expected key is not yet obtained from
a securely authenticated provider lookup, and the invoice is not verified.
It conservatively rejects split, profile, and addressable zaps.

An isolated BOLT11 verifier is also available for tests. It uses the
`lightning-invoice` Rust crate and libsecp256k1, through a separate Dart native
asset. It is not yet used by zap displays, external-wallet preflight, or NWC.
The signature is checked against a valid explicit `n` payee key; without one,
the parser recovers a key. Recovery alone does not bind the invoice to the
intended recipient: even altered contents can recover a different key. Neither
signature validity nor a provider receipt independently proves payment. The
parser checks its own structural invariants but does not replace our zap
amount, network, expiry, request-commitment, provider, or preimage checks.

An isolated outgoing-invoice inspection now combines the local amount, network,
expiry, exact request commitment and BOLT11 parser/signature checks in one
fail-closed snapshot. It makes no network or wallet calls, does not authenticate
the payee, and cannot authorize a payment. A recovered invoice key alone does
not identify the intended recipient. This synchronous inspection is not wired
to NWC or external-wallet flows; a future caller must bound work, recheck
freshness and establish the intended recipient and safe transport separately.
Tests use signed fixtures, not actual Rizful or ZEUS payments.

Local-only simulated NWC transport tests now exercise a fake loopback relay and
fake wallet using disposable test keys and a non-invoice string. The NWC
transport now tries relays sequentially for `pay_invoice` and stops after the
first publication attempt, even if its outcome is uncertain. It may try another
relay only before any publish attempt; a subscribed relay without the wallet can
therefore lead to an unknown result. Other methods retain multi-relay behavior.
This is not exactly-once delivery: relays may replay events and separate calls
can submit distinct requests for the same invoice. A null response after
publication means unknown, not failure, and the current transport success flag
does not check preimages.
One test joins outgoing inspection and a fake wallet within the test harness
only. These simulations do not connect inspection to production NWC,
authenticate a recipient, implement retry/reconciliation or durable duplicate
protection, exercise a real wallet, or permit enabling payments.

An isolated outgoing-request inspector now snapshots and verifies a signed
kind-1 note, recipient profile and zap request; it checks the expected sender,
note/recipient tags, amount, timestamp and conservative provider URL. It
rejects optional P/lnurl/k tags, split, addressable and profile zaps for now,
which can reject otherwise valid requests. One fake HTTPS test joins that
snapshot to provider lookup, callback and local invoice inspection without a
wallet. The caller must independently track the newest observed profile, active
sender and routing, recheck freshness at point of use, and manage cancellation.
Relays can hide a newer profile. The result does not authenticate the payee or
authorize network access or payment, and is not wired into the production UI.

**Current outgoing LNURL limitation:** the production external-wallet flow uses
a general HTTP client for Lightning-address discovery and provider-supplied
callbacks. It does not use the experimental destination-IP pinning or redirect
restrictions described below. The installed Tor HTTP override may route these
requests when supported and active, but this is not equivalent to the pinned
transport's SSRF protection. Avoid using untrusted recipients for external
wallet zaps while this path is under review. Connected-wallet payments remain
disabled.

The experimental pinned HTTPS transport now also has an isolated invoice
callback mode. It bounds callback/request size, requires a conservative HTTPS
host shape, rejects conflicting amount/nostr parameters, uses pinned public IPv4
and TLS, refuses redirects and compressed or oversized bodies, and cancels on
routing changes. A provider may specify a different callback host; it receives
the signed request and the user's IP address or Tor exit IP. The caller must
enforce timeout/concurrency and explicitly cancel operations; Future.timeout
alone does not cancel I/O. Local fake TLS and Tor tests are not real Android,
Rizful, live Tor or interoperability validation. This transport authenticates
neither the profile, callback relationship, invoice, nor payee; it is not
connected to the production external-wallet or NWC flow.

An isolated NWC response inspector can check whether a supplied preimage hashes
to an independently supplied invoice payment hash, with expected request ID and
method checks. NwcResponse objects can be constructed without authentication;
the inspector does not authenticate a wallet, prove settlement, or authorize a
payment or retry. Errors, malformed data and timeouts remain unknown. An
experimental optional transport hook can expose the signed request ID before
opening any relay socket, and can refuse publication if its callback fails. The
hook does not itself persist, authenticate or authorize anything. The transport
now offers an optional, single-use cooperative cancellation control. If explicitly
cancelled before publication, it prevents this invocation from publishing even
when a preparation callback finishes later. A callback may still commit its
journal after cancellation. After a publication attempt, cancellation stops
waiting but the wallet may have paid: the outcome remains unknown. Timeout on
the outer Future alone does NOT cancel the operation. This control coordinates
only one invocation in one isolate; UI lifecycle, freshness, real wallet
correlation and crash recovery still need design and real-device testing.

An isolated in-memory reservation experiment rejects duplicate network/payment
hash keys within one instance and fails closed when full. It performs no
payment and is not production protection: a new instance, restart, another
isolate/device or data loss forgets attempts. Durable ownership, safe
reconciliation after uncertain publication, cross-process/device limitations,
privacy and backup/rollback behavior remain unresolved. Neither experiment is
wired into NWC or enables real payments.

A separate experimental SQLite NWC attempt journal records a network/payment
hash and optional request ID transactionally in a private caller-supplied path.
Request IDs, like payment hashes, reveal activity and must not be logged.
It never sends a request; duplicate, busy, full, missing, corrupt, or ambiguous
outcomes do not authorize payment. Only fake-wallet tests join it to the hook;
it is not wired into the production zap UI. Schema v2 rejects old experimental
v1 files and has no automatic migration. Explicit initialization is only for a
genuinely new installation and must not be used as missing-store recovery.
Prior reservations survive normal reopen in tests, and a Linux test kills an
uncommitted writer; this is not physical power-loss certification.
A transaction may commit even if the result becomes unavailable; the journal
does not say whether publication occurred and offers no automatic release.
Old backups, deletion/reinitialization, writable-file tampering, other devices
or other journal paths can bypass it. A lookup does not authenticate the wallet
or prove publication, payment, or that a retry is safe; ephemeral replies may
be unavailable after restart. Safe ownership, recovery, wallet/request
authentication, privacy/retention, replay and real Android/SQLite testing remain
necessary. No outcome of this experiment is permission to pay.

An experimental combined receipt-checking path now joins these stages for a
single kind-1 note: signed target, signed request and receipt envelope, a
signed recipient profile, exact invoice amount and description hash, invoice
network and BOLT11 signature, optional preimage, and a provider key from the
resolver. The request's optional `P`, `lnurl`, and `k` tags are checked when
present. Only the profile-derived HTTPS address is queried; a URL contained in
a receipt or request is never fetched. The network is an explicit caller
choice. Inputs are snapshotted before awaiting the provider, and a change in
routing generation or caller-reported current profile causes rejection.

This path is **not connected to production zap UI, notifications, or NWC**.
The caller must supply a genuinely current observed signed profile, the pinned
production transport and matching routing generation. The type system does not
ensure these are safe. Future integration must recheck freshness at the point
of use, invalidate results on profile, provider, or routing changes, check the resolver
token at point of use, deduplicate by network and payment hash, limit verification
work and concurrency, and show
the provider-lookup privacy notice before making requests. Relays can hide a
newer profile, and old receipts can stop validating after provider changes.
The provider may lie; receipt and even preimage are not independent proof of a
payment. Invoices without `n` do not authenticate the intended payee merely by
recovering a public key.

A staged profile selector now preserves signed kind-0 events (not just display
metadata), verifies them on a worker, applies NIP-01 timestamp/ID tie-breaking,
and can retain previously observed versions to avoid an obvious rollback from
partial relay responses. Oversized ambiguous inputs block the affected author
instead of selecting an older profile. This selector is not connected to the
feed or provider network: relays can hide newer events, and its caller must
retain blocked state and handle freshness and routing changes. Existing relay
query completion status is not a guarantee that every relay supplied a complete
latest profile.

Provider results now carry the original non-sliding cache expiry and a token
that can be rechecked against the same resolver at point of use. That check
fails on eviction, routing changes, wall-clock expiry or rollback before
observation, and monotonic TTL expiry. It does not replace checking the current
profile, nor can caching detect an immediate provider-key change within TTL.
The original single-candidate API still performs signature work synchronously;
it must not be called on the UI isolate for untrusted batches. An experimental
bounded worker-based batch API is described below. There is a Settings privacy
notice, but it explicitly says receipt lookup is not active. No automatic
verification network requests or zap displays were enabled.

An experimental `ZapVerificationWorkflow` snapshots at most 64 inputs and one
million characters before dispatch, runs at most four worker lanes per shared
instance, and groups authenticated candidates by network and payment hash.
Identical payments are selected deterministically; conflicting validated
candidates sharing a hash are excluded. A failed input or conflict makes a
nonempty result partial; empty/wholly rejected results are unavailable, not
verified zero. A valid receipt is still a provider assertion, not independent
proof of payment. Snapshot results are read-only and must be rechecked at each
use against routing, the caller's latest-observed signed profile, and the
resolver's non-sliding cache token. Accepting a new batch supersedes the last
one. Cancellation invalidates the result and stops scheduling, but does not
abort an already-running worker or shared lookup; its slot stays occupied until
it settles (transport routing cancellation and timeout remain separate).

**Not global replay protection:** the workflow's aggregation is confined to a
single snapshot. Never add or merge results from different batches, workflow
instances, app sessions, or relay pages. The experimental journal and collector
described below do not provide a production replay registry, live feed
collection, pagination strategy, atomic publication, or global concurrency
limit.
A hostile relay can omit receipts or conflicts; a conflict discovered after a
snapshot cannot retroactively invalidate it unless the owner supplies a fresh
snapshot or cancels. Partial subtotals may omit valid zaps. All authenticated
candidates, including excluded conflict groups, are rechecked at use.
The caller must retain a monotonic routing generation, reliably track current
profile changes (and invalidate on changes, including change-back), share one
bounded instance, and treat failed/ambiguous fetches as unavailable. Worker
isolation, fake lookup and local fake-Tor/TLS tests are not performance,
real-device, live-provider, lifecycle or privacy validation. This experimental
workflow is **not connected to production displays, notifications, network
fetches, or payments**; it is not a green light to enable them.

An isolated `ZapReplayJournal` experiment stores a network/payment-hash key and
an assertion fingerprint for freshly authenticated workflow evidence, including
conflicting candidates excluded from subtotals. On a normal close/reopen it
recognizes duplicates across batches, and a previously observed conflicting
fingerprint remains quarantined. The bounded file holds at most 512 distinct
hashes and never silently evicts them. An exclusive lock file serializes
cooperating writers; missing/corrupt/oversized state, capacity exhaustion, and
stale evidence yield no decision. Initialization is explicit and must never be
used to silently recreate missing state. The journal stores no authenticated
receipt evidence and produces no totals: its decisions alone cannot authorize
any display, notification, or payment. Stored hashes can reveal activity and
require a private app-owned directory and a reviewed data-retention policy.

**Persistence limitations:** this experimental file implementation is not a
crash-proof, rollback-resistant or security-authoritative database. It flushes
the replacement file before renaming but does not fsync the parent directory;
platform/Windows rename and sudden power-loss behavior are unproven. A crash
may leave an orphan lock and fail closed; no automatic lock recovery exists.
Loss, deletion or restoration of an older but syntactically valid file cannot
be detected, nor can tampering by an actor with write access. Successful writes
may have happened even if a later failure or invalidation is reported. File
locks only coordinate writers that follow this exact protocol; a copied journal,
different path, multiple scopes or a reinitialized file can miss history.
`firstSeen` is not authority to increment a subtotal: a later conflict can
invalidate a prior classification. Existing results are not retroactively
revoked across instances. A transactional, crash-tested, rollback-aware design
and revalidation of retained signed evidence remain prerequisites for any
production cross-batch aggregation. The experimental journal has not been
connected to app storage.

A separate experimental `ZapSqliteReplayStore` adds transaction-based replay
classification on a worker isolate. An explicitly initialized private database
uses SQLite's rollback journal, `synchronous=EXTRA`, one immediate transaction
per bounded batch, schema/integrity checks, and a no-wait busy failure. Each
instance allows one operation at a time; callers must still share one instance
and bound their total number of instances. Existing payment hashes cannot be
evicted, conflicts stay quarantined, and all updates in a failed transaction
roll back. A Linux subprocess test killed a writer with an uncommitted change
and verified that reopening recovered the earlier committed state. This is not
a physical power-loss or filesystem durability certification; actual device,
filesystem, ENOSPC, I/O-failure and crash testing remains necessary. A stale
result can be rejected after the SQLite transaction has already committed.

The SQLite store is a separate experiment, not an automatic migration of the
JSON journal and not connected to app storage or displays. Initialization must
not recreate a missing store. A restored, deleted or tampered database is not
detectably rollback-resistant, and stored hashes do not authenticate receipts
or yield totals. Previously issued classifications cannot be retroactively
revoked when a later conflict arrives. Before production use, design safe
recovery and replay of retained signed evidence, cross-process ownership,
retention/privacy, rollback detection and atomic publication. It requires the
pinned Dart `sqlite3` binding and a usable native SQLite shared library. On
Linux the isolated store loader uses an already-linked `sqlite3_flutter_libs`
plugin when present; otherwise it tries the runtime SONAME `libsqlite3.so.0`
before the unversioned `libsqlite3.so`. This avoids requiring a development
symlink, but still requires a compatible trusted native SQLite runtime. The
binding caches its library per isolate; the store configures the loader before
its own first access. Android and other platform defaults are unchanged.
Linux tests used the host library, including a simulated missing unversioned
link. Android packaging, native library availability, iOS, Windows, Flathub and
release builds have not been established. Missing libraries fail closed and do
not create an empty store; the app must not rely on this store yet.

`ZapRelayCollection` is an isolated bounded collector used by an experimental
transport adapter. It snapshots at most 512 profiles, 64 receipts,
one million characters and 1,024 supplied event messages from at most eight relay sources,
requires a real EOSE from each and rejects overflow or routing changes rather
than silently truncating. It selects signed latest-observed profiles on a
worker; receipt signatures and payment claims must still be validated later.
The experimental `ZapRelayAdapter` uses separately configured relay URLs,
checks subscription IDs and filters, fails closed on CLOSED, timeout, malformed
frames, limit saturation, disconnect and routing changes, and requires EOSE
from every queried relay. It uses the installed Tor routing service and aborts
its HTTP client on cancellation. Local WebSocket tests cover success, proxy
failure without direct fallback, stalled upgrades and failures; a separate Tor
service test covers a local SOCKS tunnel. The adapter is not wired to the feed
or any automatic request path, and has not been tested with a live Tor relay
or on Android. The existing relay query helper treats EOSE, CLOSED, timeout
and truncation alike and must not be substituted for it. EOSE cannot prove
relay completeness; relays can still omit events or apply undisclosed limits.
The one-megabyte raw cap is applied after the WebSocket implementation has
assembled a message, not before the network stack allocates it. Previous signed
profiles and blocked-author state must be retained and invalidated by the
caller. Pagination, global connection limits and complete-feed collection do
not yet exist.

The relay ingress size guard now permits only kind-9735 `description` and
`bolt11` values up to the verifier's limits (16,384 and 4,096 characters,
respectively); all other tag fields retain the normal 2,048-character limit.
This is only a parsing allowance, not receipt validation.

For historical receipts, invoice expiry is checked at the provider-signed
receipt timestamp, not the current time. The timestamp is an assertion, not
independent evidence; late publication or inaccurate clocks can cause false
negatives. Unsupported split/profile/addressable zaps, requests without an
amount, and several other ambiguous cases remain unverified. Local fake-Tor,
TLS and genuine signed-invoice fixtures cover the combined path; live Tor,
Android, real-provider interoperability and an independent security review are
still outstanding.

This adds a second native Rust build hook (the existing NDK library is a
separate native asset). Its `Cargo.lock` and `--locked` build pin the Rust
dependencies. A Linux test has exercised the native binding; Android release
and cross-builds have not. Flathub source builds must obtain and vendor the
locked Cargo sources and make the native toolchain available to the sandbox;
normal developer builds may need network access to fetch them. The adapter
fails closed on invalid input or a native call error, but a missing compiler or
failed hook can stop the whole app from building, before runtime fallback.
Review dependency licenses, source vendoring, binary size and target support
before release. Published BOLT11 examples are CC BY 4.0; the Rust crate is
MIT OR Apache-2.0 and its dependencies have their own licenses.

A provider-resolution coordinator and HTTPS transport are now available for
integration tests. They are **not wired to the UI or receipt displays** and do
not make automatic requests yet. The transport rejects redirects, limits
responses, checks TLS certificates, pins vetted public IPv4 addresses, and
cancels on routing changes. In Tor mode it uses the Tor SOCKS RESOLVE extension
and connects to the resolved IP through SOCKS, without resolving the target
locally or falling back to direct connections. Proxies lacking that extension,
IPv6-only providers, onion addresses, and explicitly configured system HTTPS
proxies fail closed for now. DNS, TLS and SOCKS behavior has been tested against
local fixtures, not a real Android device or a live Tor installation.

New profile events and routing generations use separate cache entries; callers
must still choose the latest profile observed. Old receipts may no longer
validate after a provider change. Hostname checks alone do not prevent SSRF;
only use the provided pinned transport after security review.

Before re-enabling receipts or connected-wallet zaps, implement and test at
least:

* Review the experimental combined checks and integrate them only after the
  remaining privacy, lifecycle and device requirements below are met. Handle
  split, profile and addressable zaps conservatively.
* Look up the signed recipient profile and authenticate the provider signing key
  using the recipient's Lightning address over HTTPS. Cache bounded results and
  failures, bound concurrency, body size and timeouts, and fail closed on
  resolution failure. Document historical provider/key changes.
* Review and test the HTTPS/Tor transport on actual Linux and Android devices,
  including a live Tor proxy, prior to integration. Do not issue network
  requests merely from untrusted receipt URLs. Disclose provider lookup and
  IP/privacy implications in the UI before enabling it.
* Integrate and review the isolated BOLT11 implementation: validate Bech32,
  chain and integer millisatoshi amount, signed invoice structure and signature,
  and the exact description hash commitment to the signed request. Verify an
  optional preimage against the invoice payment hash. Bind the invoice to the
  amount requested before any connected-wallet request, and fail closed.
* Ensure retries and uncertain wallet responses do not imply payment success.
  The wallet itself remains responsible for payment checks. A NIP-57 receipt is
  a provider assertion, not independent settlement proof. Test adversarial and
  valid fixtures, performance, privacy, and real-world interoperability.
