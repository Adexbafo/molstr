# NWC connection, display privacy and read-lifetime checkpoint

Base: **85049fdf084b5669261965a80e0126ef40604127**, branch
`field-hardening-0.1.1`. This is an incremental source patch on the pushed wallet
authorization/uncertain-reservation checkpoint, not a replacement for it.

## Scope

Review permissions versus advertised capabilities, secret handling, local
disconnect versus wallet-side revocation, and local read subscription/socket
cleanup. No app build/install, real wallet/payment, permission expansion, key
migration, data deletion, automatic feature enablement, journal/schema change or
cryptographic algorithm/validation change is included. No new payment method is
enabled. Existing explicit payment confirmation, permanent reservation and
uncertain-outcome/no-retry safeguards remain.

## Reproduced findings

1. The wallet status view echoed remote error codes/messages and arbitrary
   method strings. The preliminary signed service-info body could also be
   displayed before status completion. A well-authenticated wallet response is
   still not a safe source of arbitrary user-visible diagnostic text: a service
   could echo connection credentials or private request details into it.
2. The read-only transport's installed-route branch discarded the cancellable
   WebSocket handle and retained a no-op abort. Cancelling during an unfinished
   HTTP upgrade could finish the local request while leaving that connection
   open. The standard read-only wrapper calls and Wallet page did not forward
   an operation cancellation token.

Before fixes, the credential-echo widget failed because its remote error text
was rendered, and the loopback handshake regression timed out waiting for the
peer connection to close after cancellation. These are reproduced source/UI and
socket-lifetime findings, not evidence of a real credential compromise or funds
loss.

## Changes

### Display privacy and permission semantics

* Wallet status uses local generic rejection text. Raw remote error messages and
  unrecognized error codes are not rendered. The transport's exceptional parse
  log is generic, without raw exception text.
* Only recognized method identifiers are displayed, deduplicated. Unknown
  service-supplied strings are omitted. The preliminary service-info body is
  replaced with a local observation message; its signature is not treated as
  permission authority.
* Relay endpoint display keeps scheme/hostname/explicit port but omits path,
  query and fragment, which can contain relay credentials. Hostname/port remain
  intentionally visible; this is not arbitrary-string secret detection.
* `pay_invoice` in service methods is labelled **advertised**, not proof that
  the specific credential permits spending, that a budget is available, or that
  the user authorized a payment. Last-response text has a captured local time
  instead of an indefinitely displayed “just now”; it is not live monitoring.
* No extra permission probe, wallet signing prompt, new encrypted method or
  secret export/copy action is introduced.

### Bounded, cancellable local reads

* Parsed NWC connections allow at most eight relay entries and freeze their
  relay list. Existing stored strings are not rewritten/deleted. Configurations
  above the bound fail closed and require separate explicit user review.
* Service-info probes snapshot their relay scope and use one overall deadline
  (positive, at most 30 seconds; default 10 seconds) across handshake/response.
  Direct constructors cannot bypass the 1–8 relay bound. Explicit cancellation
  and route changes retire results and close sockets/subscriptions; no encrypted
  request is sent by this signed-info probe.
* A response already observed from one relay is retained if a different relay
  exhausts the shared deadline. Explicit cancellation or context retirement
  still discards the result. This avoids turning a quiet peer into an eraser
  for an already-observed response.
* Read-only encrypted request fan-out is bounded to at most eight unique relays,
  including direct constructors. `get_info`/`get_balance` wrappers forward the
  existing single-use transport control. Their installed-route path now retains
  a real handshake abort handle.
* The Wallet page owns a cancellation control for each read, cancels it on
  retirement/disposal, and removes its temporary route listener. A route change
  retires an active read immediately. Late results cannot resume an expired view
  or create a follow-up check in another context. Uncooperative test futures
  remain fenced by the existing generation checks.
* These are local read-operation lifetimes, not a universal cross-page scheduler
  or proof that a remote service has erased a received request. Cancellation
  after publication cannot retract a request. A transport publication flag on a
  read-only operation is not evidence of a payment.

### Disconnect/revocation boundaries retained

Local disconnect still requires explicit review and exact original account /
connection checks before removing that account's URI and mode from secure
storage. It is **not wallet-side revocation**, does not invalidate copies of the
credential elsewhere and cannot cancel a wallet-side payment. Revoke permissions
in the wallet itself when needed. Permanent attempt records and continuity
anchors are not deleted, reset or migrated. Cancellation of read operations does
not release payment reservations or authorize payment retry.

Account-namespaced secure storage, non-echoing malformed reads, explicit
reviewed writes, credential-generation fencing, masked input and disabled
keyboard learning remain. This is not a guarantee of memory zeroization,
protection from a compromised OS, clipboard erasure or independent audit of the
platform keyring.

## Regression scope

* Seven added wallet widgets cover remote-code/message and method suppression,
  signed-info suppression while status is pending, hidden relay path/query
  credentials, and route-listener removal on route retirement/disposal. Existing
  disconnect cancellation, exact-connection rechecks, storage/account fencing
  and late-callback tests remain.
* Two new loopback transport tests cancel `get_info` and `get_balance` during an
  unfinished HTTP upgrade and observe the original peer socket closing.
* Eleven new service-info/read tests cover immutable parsed relays, parser and
  direct-constructor bounds, pre-cancelled/reused controls, handshake deadline,
  cancellation/route changes, a frozen relay snapshot, valid signed service
  information, a quiet second relay and cancellation of active read-only
  subscriptions. Only disposable loopback endpoints and synthetic keys are used.

## Completed candidate validation

* **459 Flutter passes / 0 skips across 40 selected serial files**, including all
  20 added regressions, NWC store/review/disconnect checks, both wallet paths,
  journal continuity/crash recovery, routing and receipt/display safeguards.
  Repeated red/green runs are not counted twice.
* **15 Python packaging tests passed.** Exported temporary APK/certificate text
  is synthetic fixture output, not a newly built/installed user application.
* All **five changed/new Dart files analyzed cleanly** with fatal infos enabled,
  passed formatting checks, and the source passed `git diff --check`.
* The incremental patch is verified by clean exact-base forward/reverse
  application and byte-for-byte agreement of all eight resulting candidate files.

The exact commands and selected-file list are in the delivered apply guide.
**A full-project analyzer and full Flutter suite were not rerun here.** The user's
base had 1402 Flutter passes / 3 skips; that is not a new result for this delta.
Run complete local checks before committing. Targeted results must not be
promoted to full-project, independent-audit or device acceptance. SDK-local
memory wrappers and validation runners are not included in the patch.

## Next gate

Locally validate and commit this source checkpoint before the separate
receipt/display review: evidence authority, account/note/provider scope,
deduplication/conflict exclusion, expiry and anonymous request-key privacy for
the per-note overlapping avatar stack and observed subtotal. Do not enable
background feed-wide receipt checks or fetch profile photos as a shortcut.
No production-spending approval or real-payment acceptance follows from this
patch. Any build/install or disposable-funds test remains separately authorized.
