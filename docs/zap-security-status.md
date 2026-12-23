# Current receipt/display privacy increment on `21a64cc`

The current source-only increment is based on
`21a64cc4dd9edac0c1e767ef85ed93618857a436`. See
[zap-receipt-privacy-checkpoint.md](zap-receipt-privacy-checkpoint.md) for
irreversible observed-context retirement, pending-provider capacity tracking,
public-request-key attribution limits, validation and retained deployment gates.
No rebuild/install, real payment, credential/data migration, journal reset,
validation relaxation or automatic feature enablement is included. Earlier
checkpoint entries below are historical; do not reapply their patches here.

---

# Current NWC connection/read-lifetime increment on `85049fd`

The current source-only increment is based on
`85049fdf084b5669261965a80e0126ef40604127`. See
[nwc-connection-lifetime-checkpoint.md](nwc-connection-lifetime-checkpoint.md)
for credential-safe status display, advertised capability versus permission,
bounded/cancellable reads, socket cleanup, validation and retained revocation
limits. No rebuild/install, real payment, credential migration, journal reset,
schema change or feature-enablement approval is included. Previous checkpoint
entries below are historical; do not reapply their patches on this base.

---

# Current wallet authorization increment on `85b11dd`

The current source-only increment is based on
`85b11ddf8196910c648c6ef557c917e10181679c` and is described in
[wallet-authorization-reservation-checkpoint.md](wallet-authorization-reservation-checkpoint.md).
It preserves connected-mode retirement across parent rebuilds and treats an
unavailable reservation acknowledgement as uncertain. No rebuild/install,
real payment, data/schema change, journal reset or feature-enablement approval
is included. Earlier checkpoint entries below are historical; do not reapply
previous patches already committed in this base.

---

# Current combined increment on `633cce5`

The current source-only delta is based on
`633cce55ccec4757161b94dfef37d9d3db696251`, which already contains the user's
UI overhaul, restored Dev ribbon and Messages account-lifetime correction.
See [wallet-zap-display-checkpoint.md](wallet-zap-display-checkpoint.md) for the
combined wallet/receipt-display and relay-health/privacy-wording scope, current
validation limits and deferred build gates. This supersedes older base-relative
instructions below. Apply the new combined patch once, never the old wallet
patch on top. No rebuild, data reset or real payment is included.

---

# Wallet/display source batch on `2d664e6`

See [wallet-zap-display-checkpoint.md](wallet-zap-display-checkpoint.md) for the
current source-only increment and its validation/rebuild gates. Both wallet
paths remain explicit: external invoice context now survives as a frozen review
snapshot, and the connected runtime also rejects relay-service replacement.

The per-note verification control now displays overlapping **public request-key
avatar placeholders plus an observed sats subtotal**, only after the explicit
receipt check. No sender profile/photo lookup, automatic feed-wide provider
check, persistent total, payment-response-derived badge or zap notification is
enabled. Receipt checks are also scoped to account/configured relays and expire
on inactive-only focus loss. The historical sections below must not be read as
instructions to bypass these gates or simply flip an old disabled feature flag.

# Current checkpoint: explicit, expiring receipt checks

The current integration is `ZapReceiptSession` and the per-note
`VerifiedZapButton`. It requires a second explicit **Check receipts now** action
after a privacy notice. It uses the strict relay adapter, latest observed signed
profile selection, pinned provider resolver, native BOLT11/NIP-57 workflow and
single-snapshot deduplication. Provider assertions are not settlement proof or
complete global totals. Conflicts are excluded; refreshing replaces the previous
subtotal. There is no persisted running total, automatic provider enrollment,
notification authority or payment authority.

Capacity is shared and held through cancellation until underlying work settles.
Routing/background/cancellation/disposal invalidates evidence, and badges expire
within two minutes or sooner on resolver invalidation. No receipt-supplied URL
is followed. Legacy `validateZapReceipt` still returns null; old tally/watch paths
must not be revived to bypass this manual verification boundary.

External-wallet invoices have account/route/expiry handoff guards and explicit
acknowledgment before exposing provider-proxied, non-request-committed invoices.
No automatic wallet launch retry or spending fallback is added.

## Connected-wallet review context

`ConnectedZapSheet` retires the entire sheet's consent when its target,
identity service, relay service, routing service or configured relay list is
replaced. The relay-list snapshot also catches in-place mutations, including
queued callbacks before a parent rebuild. Returning to the original context
does not re-arm a retired sheet. Route notifications retire consent and the
route listener is transferred/removed with widget replacement/disposal.

Preparation captures the target, relay list and services before asynchronous
work. Existing generation/account/wallet/foreground/timeout checks additionally
bind to that snapshot, rather than rereading replacement widget services.
Late results/errors from retired context do not overwrite the retirement
notice or appear as a new recipient's outcome. The sheet initializes its
foreground state from the lifecycle already observed at mount.

These are UI consent/scope fences, not a replacement for the process-wide
coordinator, permanent attempt reservations or continuity anchor. Cancellation
cannot undo a wallet request already published; backend classification continues
under existing rules. The retired sheet cannot repeat the attempt, and the
user is directed to the original wallet history. No new permission, spending
fallback, automatic retry, journal reset, cryptographic change or settlement
claim is introduced. Amber focus handling is unchanged: non-resumed signing
activity is not blanket-cancelled. Network/signer work already started may
finish; this increment does not promise transactional rollback across services.

## External Lightning acquisition context

`ZapSheet` snapshots the identity service, credential mutation generation,
recipient, note, relay list and transport context before its first account read.
It checks that context after asynchronous account reads and at acquisition
stages. Discovery from an obsolete context cannot open a new signer; a signed
result completed after credential mutation (including A→B→A), sender, recipient,
relay or routing changes is not sent to the invoice provider. Account reads and
signing stay bound to the captured identity service, not a replacement widget's
service. The shared acquisition helper also rechecks cancellation/routing after
its post-sign account read, before entering the callback stage.

No automatic retry is added. When these guards detect obsolete context, the
sheet requires a deliberate fresh request. Parent replacement/disposal still
retires the request using the existing cancellation path. Signing already
started may finish, and network requests already sent cannot be recalled; late
results are discarded rather than reused. This is not a transaction across
account, signer and provider, or a payment/settlement or duplicate-payment
proof. Sender reads without an identity mutation notification cannot observe an
unreported change away and back between reads; credential generation guards
cover mutations reported by `IdentityService`.

Focus loss alone does not cancel loading/signing: Amber activity transitions
remain supported, with the existing foreground-only invoice display gate.
Support's Lightning address remains QR/copy-only; no launch action is added.
Connected-wallet payments, receipt rules, invoice validation and cryptographic
implementations are unchanged. Regression coverage uses fixture identities,
loopback/mock providers and injected launches, not live payments or hardware
signer acceptance.

## External Lightning wallet handoff

`ZapSheet` now requires a separate **Open external Lightning wallet?** confirmation
before platform dispatch. The scrollable review snapshots the recipient name,
Lightning address, public key, optional note ID, exact sats amount, commitment
category and full verified invoice. It explains that the external wallet is
outside MolStr's Tor routing and that opening it is not payment confirmation.
Recipient identity and fees must still be independently checked in that wallet.
Provider-proxied invoices still require the existing explicit acknowledgment;
confirmation does not upgrade them to request-committed invoices or connected-
wallet authority. Standard tips do not promise a Nostr zap receipt.

The displayed invoice is tied to the sender's credential mutation generation,
including pending mutations and A→B→A changes, as well as existing account,
routing and expiry checks. After confirmation, the same immutable handoff and
current account/context are rechecked after asynchronous reads and immediately
before the platform call. Queued launch/copy callbacks cannot use a replacement
handoff, even if its invoice text is identical. Recipient/view/service changes
invalidate undispatched invoice context; lifecycle interruptions at any observed
non-resumed state, including inactive-only, retire a displayed invoice and its
pending confirmation authority. An already-open review may still show its
captured invoice text until dismissed; it is not renewed authority, and the
post-dialog checks reject dispatch from an invalidated context.

Loading/signing is not blanket-cancelled on focus loss, since Amber can open an
activity. A signer interruption returning to resumed before quote completion can
continue; a quote completing while MolStr is non-foreground is not exposed and
is not silently revived on return. Existing provider requests may still finish;
this is a manual-presentation/dispatch gate, not a promise to cancel every
background HTTP/signing operation. Amber/Orbot timing still needs device testing.

A sheet owns **at most one platform launch attempt**, consumed before dispatch
whether the launcher returns true, false or throws. Its invoice QR/text/copy and
further request/connected-wallet actions disappear, the local invoice timer is
cancelled, and it remains terminal across parent updates and lifecycle events.
A persistent message says payment is unconfirmed and to check wallet history
before closing and deliberately starting another request. Cancel before launch
is inert and does not consume the invoice or request another one. Stale launch
completion notices are not attributed to changed/disposed context. Clipboard
failures are handled without wallet launch; a write already handed to the
platform cannot be recalled, but queued stale writes are rejected.

This is a **local sheet-instance safeguard**, not a durable/global duplicate-
payment journal. Copying/scanning an invoice, reopening a new sheet or actions
in another app are outside the one-shot launch guard. MolStr does not know
whether an external payment occurred. No automatic retry, settlement badge,
provider polling, spending fallback, new invoice-validation algorithm or extra
NWC permission is added. The connected-wallet coordinator and its permanent
journal are unchanged. Tests use existing public invoice/request fixtures,
injected launch functions and mocked clipboard operations; they do not launch
a real wallet or authorize payment.

## Explicit connected-wallet integration

`ConnectedZapSheet` is the only spending UI. It is separate from external invoice
display, collects explicit privacy/no-retry consent, opens the existing permanent
journal (or offers confirmed first-install provisioning), and fetches a signed
recipient profile before final amount/address/wallet confirmation. It passes the
exact expected profile and sender to the coordinator; the coordinator must
reconfirm that profile on its own bounded relay snapshot before paying.

`GuardedNwcRuntime` retains one process-wide coordinator/capacity domain. Reopening
a sheet does not free unsettled capacity or reset retained profile observations.
`IdentityService` and **all** `NwcStore` instances now bump process-wide credential
fences synchronously before mutation and on completion/failure. The coordinator
checks both pending mutations and generations, including after signing and at the
publication boundary. A→B→A cannot resurrect authority. Replacing the runtime's
identity/routing objects fails closed until restart.

Only exact-request-committed invoices pass the connected path. Rizful's upstream
provider-proxied invoices may work in the acknowledged manual flow while being
intentionally rejected here. A permanent journal reservation precedes attempted
wallet publication. No retry, missing-store recreation or reset UI is provided.
Cancellation/closing after reservation is classified conservatively as unknown;
backgrounding during an already-confirmed signer prompt may still complete the
single confirmed attempt. A matching authenticated wallet preimage is an observed
wallet assertion, not an automatic badge or independent settlement proof.

`ZapRecoveryPage` performs installation-wide local journal lookup through an
independent read-only reader, without requiring a signer, connected wallet,
routing service or payment-runtime initialization. Results identify their exact
reviewed hash and originally recorded wallet; edits, focus interruption and
stale caller contexts cannot restore an earlier view. Clear view never clears
reservations or continuity state. See [recovery read safety](zap-recovery-read-safety.md).
Found and absent rows never authorize retries. Android SQLite,
secure storage, Amber/Orbot lifecycle and hardware behavior must still pass
physical-device acceptance before release. Local continuity anchors cannot detect
rollback of both stores or an older valid same-anchor journal.

See [field-hardening-patch-status.md](field-hardening-patch-status.md) for validation
and remaining device/release gates. This is not an independent security audit.

---

## Historical slice notes (not current release claims)

All sections below are retained implementation history. Statements that the
receipt UI/coordinator are unwired or NWC payments are disabled are superseded
by the current integration above; automatic totals/notifications stay disabled.

# Zap safety: temporary fail-closed mitigation

This is not the planned final zap verification implementation. The current
receipt parser cannot authenticate a receipt against the recipient's Lightning
provider, establish a verified note/recipient binding, or validate the invoice.
Until those checks exist, `validateZapReceipt` returns null for every receipt.
The UI hides totals and senders, stops receipt watches, and filters zap
notifications. Missing data must not be read as a zero balance or proof that a
zap did not happen. Other interactions are unaffected.

Connected-wallet zaps remain disabled because automatic wallet payments still
require production coordinator promotion and physical-device validation. Before
presenting an external-wallet invoice, MolStr now routes Lightning-address
discovery and vetted HTTPS callbacks through `ZapProviderHttpsLookup` (public
IPv4 pinning, TLS hostname verification, no redirects, bounded uncompressed
responses, cooperative socket cancellation on timeout or sheet dismissal, and
fail-closed active `TorProxyService` SOCKS5 `RESOLVE`/`CONNECT` with route
continuity checked across external signing) and verifies the returned invoice
with `inspectOutgoingZapInvoice` (Bech32 checksum, Bitcoin mainnet network,
exact millisatoshi amount, expiry, SHA-256 `description_hash` commitment to the
exact signed zap request bytes, and native BOLT11 secp256k1 signature/parser
validation). Neither TLS nor BOLT11 signature validity authenticates the human
recipient, and profile/game Lightning addresses can still reflect unverified or
outdated relay metadata. Providers that omit the description hash, use HTTP
redirects, IPv6-only endpoints, or non-standard callback parameters will fail
closed, even if they might otherwise be compatible. Verify the amount and
whatever recipient information the wallet can actually display. A Lightning
invoice may not provide an independently verifiable human-readable recipient. Do
not pay if uncertain. Check the wallet for status before any retry.

An isolated receipt-envelope checker now verifies Nostr signatures, the note
author/recipient and target tags, and a supplied expected provider key. It is
not used for displays or payments: the expected key is not yet obtained from
a securely authenticated provider lookup, and the invoice is not verified.
It conservatively rejects split, profile, and addressable zaps.

A native BOLT11 verifier (`molstr_bolt11`) uses the `lightning-invoice` Rust
crate and libsecp256k1 through a separate Dart native asset. It is now used by
external-wallet invoice verification (`inspectOutgoingZapInvoice`), while zap
displays and automatic NWC payments remain disabled.
The signature is checked against a valid explicit `n` payee key; without one,
the parser recovers a key. Recovery alone does not bind the invoice to the
intended recipient: even altered contents can recover a different key. Neither
signature validity nor a provider receipt independently proves payment. The
parser checks its own structural invariants but does not replace our zap
amount, network, expiry, request-commitment, provider, or preimage checks.

An outgoing-invoice inspection (`inspectOutgoingZapInvoice`) combines the local amount, network,
expiry, exact request commitment and BOLT11 parser/signature checks in one
fail-closed snapshot. It makes no network or wallet calls, does not authenticate
the payee, and cannot authorize an automatic payment. A recovered invoice key alone does
not identify the intended recipient. It is used before displaying an external-wallet
invoice, and is not wired to automatic NWC payments or receipt displays.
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

**External-wallet LNURL hardening & remaining limits:** the external-wallet flow
(`lnurl.dart`, `zap_service.dart`, and `zap_sheet.dart`) no longer uses a
general HTTP client; it uses `ZapProviderHttpsLookup` and
`inspectOutgoingZapInvoice`, requires an installed `TorProxyService` in
production, aborts in-flight discovery/callback sockets on timeout, sheet
dismissal, or routing changes, and rechecks active signer identity and routing
generation after external signing (`Amber`/remote signer) before sending the
signed zap request to the callback. However, external-wallet zaps still accept a
caller-supplied `lud16` from feed/profile/game UI without multi-relay latest
profile authentication, and a valid TLS certificate or BOLT11 signature still
does not authenticate the human recipient. Real Android and live Tor testing
remain outstanding, and connected-wallet NWC payments remain disabled.

**Release hygiene & native packaging boundaries:** welcome, wallet, settings,
and release documentation copy have been aligned so connected-wallet NWC zaps,
zap receipt totals, and zap notifications are explicitly described as disabled
(with Wallet NWC connections limited to read-only status/balance checks and
unknown-payment recovery guidance pointing users to wallet history before any
retry). `molstr_bolt11` enforces `rust/Cargo.lock` + `rust/rust-toolchain.toml`
in `hook/build.dart` (`--locked`, plus `--offline` under
`MOLSTR_CARGO_OFFLINE=1` or `CARGO_NET_OFFLINE=true`) and exposes a non-throwing
known-answer runtime self-check (`probeBolt11NativeRuntime()`). `zapSqlite`
overrides `OperatingSystem.android` with `openAndroidSqliteBundled` (loading
`libsqlite3.so` only from the APK's verified linker namespace without
`/proc/self/cmdline` path fallbacks) and exposes `probeZapSqliteRuntime()`
requiring SQLite `>= 3.37.0` plus transactional/constraint/integrity checks;
because `sqlite3_flutter_libs` is not yet bundled in `pubspec.yaml`, Android
SQLite remains fail-closed (`unavailable`) until a reviewed native-library
packaging update lands.

**Dark/unwired outgoing NWC payment coordinator (`OutgoingZapPaymentCoordinator`):**
`lib/core/payments/zap_outgoing_payment_coordinator.dart` joins the production
outgoing kind-1 zap pipeline in one single-attempt, fail-closed coordinator
without wiring it to `ZapSheet`, `WalletPage`, or any UI surface:
1. Checks `probeBolt11NativeRuntime()` and `probeZapSqliteRuntime()` before
   opening journals, relays, or signers.
2. Opens the canonical schema-v3 journal via
   `ZapNwcJournalContinuity.openExisting()` (never auto-provisioning or
   resetting `uninitialized` / `continuityBroken` states) and exposes read-only
   `lookupRecordedAttempt()` reconciliation checks.
3. Collects signed kind-0 recipient profiles across configured `wss://` relays
   via `ZapRelayAdapter` + `selectObservedZapProfiles`, retaining latest
   verified profiles and permanently blocking oversized-profile authors per
   instance so partial relay responses cannot roll back newer profiles and
   silent mid-confirmation `lud16` rotations fail closed.
4. Signs kind-9734 zap requests through `IdentityService` and re-verifies live
   signer identity, per-account `NwcStore` wallet + encryption config,
   monotonic revision fences, and `TorProxyService` routing generation across
   external signing (`Amber` / `NIP-46` bunker) and again immediately before
   `ZapNwcAttemptJournal.reserve()`.
5. Acquires and validates Bitcoin mainnet invoices via `ZapProviderHttpsLookup`
   + `acquireOutgoingZapInvoice`, records `bitcoin:<paymentHash>` with
   `walletPubkey` and `requestId` in `attempts_v3.sqlite`, executes a single
   guarded `sendNwcRequest('pay_invoice')` over `NwcRelayRoute`, and classifies
   post-reservation or post-publication uncertainty as `unknownOutcome` (or
   `duplicateBlocked` on pre-socket journal hits) with zero automatic retry and
   active-slot retention until background work settles.
Connected-wallet zaps remain disabled in the UI until Android `libsqlite3.so`
bundling, explicit first-time journal provisioning UX, and physical-device /
live-Tor / real-wallet validation are completed.

The pinned HTTPS transport (`ZapProviderHttpsLookup`) has an isolated invoice
callback mode used by the external-wallet sheet and outgoing acquisition tests.
It bounds callback/request size, requires a conservative HTTPS
host shape, rejects conflicting amount/nostr parameters, uses pinned public IPv4
and TLS, refuses redirects and compressed or oversized bodies, requires an
installed `TorProxyService` in production, and cancels on
routing changes. A provider may specify a different vetted HTTPS callback host; it receives
the signed request and the user's IP address or Tor exit IP. The caller must
enforce timeout/concurrency and explicitly cancel operations; Future.timeout
alone does not cancel I/O. Local fake TLS and Tor tests are not real Android,
Rizful, live Tor or interoperability validation. This transport authenticates
neither the profile, callback relationship, invoice, nor payee; it is not
connected to NWC automatic payments.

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

The experimental NWC transport now fails closed if it processes an EVENT on
its response subscription before attempting a `pay_invoice` publication. It
latches the candidate before authentication or asynchronous parsing, prevents
relay fallback for that invocation, and reports a sanitized exception. An
untrusted relay can therefore deny service with a malformed candidate. This is
not evidence of wallet identity or payment and does not clear a reservation or
permit retry; unread frames, other clients/devices and relay replay remain out of
scope. Read-only methods retain their previous handling. Connected-wallet zaps
remain disabled.

The NWC `pay_invoice` path now enforces mandatory call-site guards and explicit
relay routing: the unused unguarded `walletPayInvoice` helper has been removed,
`sendNwcRequest` accepts only `get_info`, `get_balance`, and `pay_invoice`
(rejecting other spend-capable or unknown methods before signing or socket
setup), and every `pay_invoice` call requires a single-use
`NwcPublicationControl`, `beforePublish`, synchronous post-EOSE
`beforePublicationAttempt`, and an explicit `NwcRelayRoute`. Production
`NwcRelayRoute(TorProxyService)` requires the supplied `TorProxyService` to be
actively installed (`isInstalled`), refuses silent direct fallback when Tor is
enabled on an unsupported platform, accepts only `wss://` domain relays
(rejecting cleartext `ws://`, IP literals, local names, and `.onion` relays
when Tor is disabled), aborts half-upgraded or open WebSocket `HttpClient`
connections immediately on cancellation or routing changes, and rechecks routing
currency synchronously right before `sink.add`. A route change after a
publication attempt resolves to `null` (unknown outcome) without trying another
relay. Loopback `ws://127.0.0.1:<port>` relays are restricted to a
`@visibleForTesting` route constructor. Connected-wallet zaps remain disabled,
and production coordinator promotion and real-device validation remain
outstanding.

A synchronous NWC `pay_invoice` hook runs a caller
check after relay subscription and immediately before the publication attempt.
A false result or exception stops this invocation without relay fallback and
without exposing exception text. It is required for `pay_invoice` and is not
wired to the
zap UI. The caller must recheck current identity,
routing, request and invoice freshness, cancellation and clock after any costly
work, and must not rely on unobserved changes. No await occurs between this
check and the attempted send in the same isolate. It is not a durable marker,
recipient authentication, payment authorization, exactly-once protection, or a
replacement for recovery, a whole-operation deadline and independent review.
After publication the result may still be unknown; never retry automatically.

An isolated in-memory reservation experiment rejects duplicate network/payment
hash keys within one instance and fails closed when full. It performs no
payment and is not production protection: a new instance, restart, another
isolate/device or data loss forgets attempts. Durable ownership, safe
reconciliation after uncertain publication, cross-process/device limitations,
privacy and backup/rollback behavior remain unresolved. Neither experiment is
wired into NWC or enables real payments.

A separate experimental SQLite NWC attempt journal (schema v3) records a
`(network, paymentHash)` primary key together with the mandatory 64-hex
`walletPubkey` and mandatory signed NWC `requestId` transactionally in a
canonical private directory (`zap_nwc_journal/attempts_v3.sqlite`), paired with
an explicit `ZapNwcJournalContinuity` anchor stored via `FlutterSecureStorage`
(with no delete/reset helper). NWC connection URIs, client secrets, BOLT11
invoices, and preimages are never stored in the journal; request IDs, wallet
pubkeys, and payment hashes still reveal payment activity and must not be
logged. It never sends a request; duplicate (whether from the same wallet or a
switched wallet), busy, full, missing, corrupt, symlinked, WAL-sidecar, or
continuity-mismatched outcomes fail closed and never authorize payment. Only
fake-wallet tests join it to the hook; it is not wired into the production zap
UI. Schema v3 rejects experimental v1 and v2 files without automatic migration.
First-time provisioning (`provisionFirstTime()`) is permitted only when neither
the keystore continuity anchor nor any journal/legacy file exists; if the SQLite
file is deleted, replaced with a file carrying a different `continuityId`, or
present when the continuity anchor is wiped, both `openExisting()` and
`provisionFirstTime()` fail closed with `continuityBroken` instead of recreating
an empty database. Prior reservations survive normal reopen in tests, and a
Linux test kills an uncommitted writer; this is not physical power-loss
certification. A transaction may commit even if the result becomes unavailable;
the journal does not say whether publication occurred and offers no automatic
release. Without a hardware monotonic counter, restoring a full-device backup or
an older valid snapshot of the *same* database that matches the stored
`continuityId`, an uninstall/reinstall that clears both secure storage and app
files, root/debug writable-file tampering, or another device/client can still
bypass local duplicate detection. A lookup exposes `walletPubkey` and
`requestId` for correlation (`matchesWallet`) but does not authenticate the
wallet or prove publication, payment, or that a retry is safe; ephemeral replies
may be unavailable after restart. Real Android/Keystore/SQLite testing, privacy
and retention review, and production coordinator promotion remain necessary. No
outcome of this experiment is permission to pay.

A Linux-only test now kills a standalone Dart worker at selected reservation
and toy loopback-WebSocket checkpoints, then reopens the database using the
experimental journal. The worker writes rows into the v3 schema with direct SQLite calls;
it does NOT exercise `ZapNwcAttemptJournal.reserve`, real NWC publication, an
app restart, or a wallet in the killed process. A test-only observer treats
found and missing rows as unknown, not retry authorization. An
older valid backup matching the same continuity anchor can hide a reservation.
These process-kill tests do not prove physical power-loss durability or detect
full-device rollback or other devices.

A separate Linux subprocess experiment now calls the real experimental NWC
preparation callback and journal reservation, kills the Flutter test worker
after reservation succeeds and before that callback returns, then uses a fresh
worker to reopen the journal and perform an explicit duplicate probe. A
loopback TCP trap records unexpected connection attempts; it is not a working
relay or wallet. This test does not exercise send/response crash boundaries,
production app restart or recovery, real wallet payment, rollback detection,
other devices, or power loss.

A further test releases real NWC preparation, lets a loopback WebSocket fixture
observe the response subscription while withholding EOSE, kills that test
worker, and reopens the reservation in a fresh worker. It checks for no payment
event and no additional connection during its bounded observation. The fixture
is not a wallet; the test does not cover post-send crashes, actual app recovery,
other clients or physical power loss.

Another Linux test releases EOSE, observes one NWC request EVENT at the loopback
fixture, withholds the wallet response, kills the test worker and reopens the
reservation. A fresh worker checks the captured event signature, request ID and
synthetic encrypted payload, then tests duplicate refusal. The relay fixture is
not a wallet; the test shows no settlement and no production recovery or app
restart. Relay replay, other callers/devices, rollback and power loss remain
outside this result. The outcome without a wallet response stays unknown.

A separate Linux test pre-signs fake-wallet responses inside the test worker,
sends wrong-signer and wrong-request replies and observes no completion during
bounded waits, then delivers a correlated signed/encrypted synthetic response. It
kills the worker only after transport return and matching-preimage inspection.
A fresh test worker still treats the reservation as unknown: the journal does
not persist the response. The fixture is not an independent wallet or proof of
settlement, and this does not exercise production app restart, power loss or
an integrated recovery coordinator.

A test-only guarded coordinator candidate in `test/support/` now owns one
kind-1 note zap sequence over signed fixtures without relying on the older
synthetic mark bridge. A bounded in-memory owner issues single-use action tokens
and retains its active slot until cancelled discovery, callback, or reservation
operations settle. Outgoing discovery in `ZapProviderResolver` now binds the
vetted HTTPS callback URL, integer millisatoshi limits, provider key, observed
profile ID, recipient pubkey, discovery URI and routing generation to the same
coalesced lookup pool and non-sliding cache lifetime; vetted cross-host HTTPS
callbacks are permitted when delegated by the discovery response, subject to
`ZapProviderHttpsLookup` public IPv4 pinning, TLS hostname verification, no
redirects, bounded uncompressed bodies and active Tor SOCKS5 `RESOLVE`/`CONNECT`
without direct fallback. An isolated `acquireOutgoingZapInvoice` stage joins
outgoing request inspection, profile/route-bound discovery, pinned callback
execution and BOLT11 invoice inspection, and exposes a synchronous
`isStillValid` check that revalidates caller state, routing generation, resolver
cache freshness and both inspectors at reservation and inside the post-EOSE NWC
gate. The test candidate requires a wallet-bound, non-null signed request ID in the
v3 journal before opening a relay socket and calls `sendNwcRequest` through an
explicit `NwcRelayRoute` (`loopbackForTesting` for local fixtures or an
installed `TorProxyService` for `wss://` fixtures) with disposable fixture keys.
Any post-reservation
refusal, early relay event, timeout, error, cancellation, `notFound` lookup, or
journal/continuity error remains unknown rather than retry authorization, and a
matching preimage is only a correlated wallet observation, not independent
settlement proof. Local TLS, cross-host TLS, fake Tor SOCKS5 (including 3-hop
discovery, callback, and `wss://` NWC routing) and Linux
subprocess `SIGKILL` tests (at pre-send and post-send across a surviving
loopback relay, reopening through `ZapNwcJournalContinuity`) exercise this
composition. Keep-out boundaries for connected-wallet zaps remain unchanged:
no NWC UI or production app storage wiring, no live provider/Tor/Android device
validation, no real wallet, no durable action identity or cross-process/device
lock, no global-latest profile guarantee, and no power-loss or full-device
rollback certification. Connected-wallet zaps remain disabled.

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
