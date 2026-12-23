# Receipt/display privacy and retirement checkpoint

Required base: **21a64cc4dd9edac0c1e767ef85ed93618857a436**, branch
`field-hardening-0.1.1`. This is an incremental source patch after NWC connection
privacy/read-lifetime hardening. Do not reapply earlier committed patches.

## Scope and retained gates

Review what may populate the explicit, single-note observed-zap subtotal and
public request-key avatar stack. No rebuild/install, real payment, signing prompt,
permission expansion, account/storage migration, journal/schema change,
cryptographic algorithm/validation change, automatic notification, background
feed-wide verification or profile-photo fetching is included. This is not
production-spending approval or an independent audit.

The existing workflow remains the authority boundary: checked note/request /
receipt context, invoice inspection, authenticated provider resolution, bounded
input snapshots, duplicate suppression, conflict exclusion and point-of-use
freshness checks. Its validation/aggregation logic is unchanged by this patch.
Failed/empty checks remain unavailable, not an assertion of zero zaps. A refresh
replaces one bounded snapshot; it never adds independent snapshot subtotals.

Raw kind-9735 data, the legacy null-returning receipt validator, ordinary
engagement caches, wallet replies and payment preimages are not converted into
avatar/subtotal authority. The legacy thread path stays unavailable rather than
being re-enabled through a shortcut. Per-note observations are not a profile /
account badge, a globally complete total, independent settlement proof or proof
of a human donor's identity.

## Reproduced findings

### 1. Observed context failure could be reversible

A callback returning false or throwing could hide an aggregate on one read and
allow the same evidence to reappear when the callback recovered, without a new
explicit verification. Loss of routing installation without a generation event
was not checked at each session boundary/read. An in-flight collection could
also outlive such an observed failure and regain authority on restoration.

The session now checks live routing availability as well as its caller scope,
and latches an **observed** scope failure for that consent revision. It retires
old evidence/work and does not recover authority merely because a getter, HTTP
override or callback starts working again. Only a newly admitted explicit
verification resets the latch. The existing two-minute monotonic age limit and
provider-cache/profile validity checks remain; an observed expiry/invalid result
cannot be resurrected by a later read.

This is not a claim to detect every transient platform/override change that
produces no event and is never observed. Proper routing-generation notifications
remain required. It also does not prove that an enabled proxy setting is a
working Tor connection.

No synchronous ChangeNotifier notification is emitted by an aggregate getter,
which may run during widget build. An already-running expiry tick is retained
long enough to clear the visible subtotal/avatars safely. Explicit lifecycle or
route cancellation still notifies immediately. Replacing a note/account/relay
scope continues to retire the original modal and its queued callbacks.

### 2. Logical provider timeout could release shared capacity too early

The resolver intentionally returns a logical timeout before an uncooperative
provider operation's result future settles, while retaining its own local slot.
The receipt session previously released its shared UI-isolate display-check slot
when that logical result returned. Dismissing/reopening could then create a new
resolver/session despite the original provider work still settling.

A private receipt-only wrapper now records each started provider result future
separately from the resolver deadline. It forwards cancellation at most once per
operation on receipt retirement/disposal. Shared receipt-check capacity in the UI isolate and the
session's busy state remain held until the started result futures actually
settle, including late success or error. A logical verification future may have
returned while `busy` is still true. No new relay/provider check is admitted in
another receipt session during that interval.

Cancellation is best effort and does not prove a remote provider forgot a
request. Settlement here means the transport operation's result future, not an
independent OS-level proof of socket destruction. Transport implementations must
honor their existing abort/completion contract. If a started operation provides
no usable completion future or never settles, capacity stays fail-closed rather
than being guessed free. There is no reset/data-deletion workaround in this
patch. Provider resolver/payment behavior outside the receipt-session wrapper is
unchanged, and payment reservations are never released by receipt cancellation.

## Attribution and privacy

The stack still uses up to four deterministic overlapping **public request-key
placeholders**, plus overflow. No profile names/photos are fetched, and no
anonymous payload is decrypted or used to identify a human. Repeated payments
from one key do not become multiple unique keys; distinct keys do not establish
distinct people. Totals use accepted receipts, not avatar count.

The observed-subtotal control's screen-reader/tooltip label now explicitly says
the count is public request keys, **not verified people**, and photos are not
fetched. This preserves the icon-only desktop/mobile control and layout while
making the attribution caveat available without opening the detail sheet.

Provider lookups remain behind the existing explicit privacy notice and Check
action. Merely mounting a card, opening details, scrolling, or restoring focus
starts no lookup. Resolver cache hits do not extend their original deadlines;
current observed profiles/keys are not proof of globally latest profiles or
historical human attribution. A remote provider may change while cached; no
unobserved remote change can be inferred locally.

## Regressions and validation

Ten added cases cover callback false/throw, lost route installation, restoration
during collection, route loss before provider lookup, logical timeout capacity,
late success/error after cancellation/disposal, and retirement of a visible
stack after an observed route loss. The existing positive snapshot check also
asserts the new screen-reader caveat. Before fixes, three scope tests and the
logical-timeout capacity test failed against the exact base. They pass after the
fixes. The tests use disposable fixtures and controlled futures, never real
payments or live providers.

Completed candidate checks:

* **578 Flutter passes / 0 skips across 52 selected serial files**, including
  receipt authority/envelope/workflow, resolver/provider transport, relay/profile
  collection, raw-engagement fail-closed behavior, display scope/attribution,
  wallet authorization/no-retry, NWC connection lifetimes and signer consent.
  Repeated red/green runs are not counted twice.
* **15 Python packaging tests passed.** Temporary APK/certificate output is
  synthetic fixture data, not a newly built or installed user application.
* All **four changed Dart files analyzed cleanly** with fatal infos enabled,
  passed formatting, and source passed `git diff --check`.
* Exact-base patch verification checks forward/reverse application and
  byte-for-byte agreement of all seven resulting candidate paths.

The separately delivered apply guide includes commands and the selected-file
list. **Full-project analysis and the full Flutter suite were not rerun here.**
These targeted checks are not independent-audit or device acceptance. The user's
base had a clean analyzer and 1422 Flutter passes / 3 skips; those results must
not be relabelled as this delta's results. SDK-local memory controls and
validation scripts are not shipped in the patch.

## Next checkpoint

Apply once on the exact base, run complete local source validation, review the
seven expected paths and commit only after clean summaries/status. Keep builds,
installs and real payments deferred. After this source checkpoint, review the
remaining release/device acceptance checklist explicitly; no-spend confirmation,
permission rejection, cancellation, lifecycle, stale/expiry and uncertain-outcome
checks must not be replaced with an exploratory second payment. Any later
combined Dev build or disposable-funds test needs separate authorization and
must preserve all installed Android/Linux identities and user data.
