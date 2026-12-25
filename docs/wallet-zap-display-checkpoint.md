# Combined UI / wallet / note-zap source checkpoint

Required base: **633cce55ccec4757161b94dfef37d9d3db696251** on
`field-hardening-0.1.1`. The remote commit was fetched and checked exactly.
It already includes the user's UI overhaul, restored development ribbon and
Messages account-lifetime correction (user-reported analyzer clean,
1367 Flutter passes / 3 skips and 15 Python passes).

This delta includes the previously unapplied wallet/zap batch plus the two
remaining UI review items. Apply the combined patch once; do not stack the old
wallet patch, the Messages updater or earlier committed patches with it.
No app build, install, real payment, account/credential change, data reset,
permission expansion, journal provisioning/reset or schema change is included.
Installed device binaries remain the earlier dff188c checkpoint.

## Preserve the committed UI

The desktop rail/feed/status-pane layout, new-message FAB, development ribbon,
Messages account-lifetime fix and its four committed tests remain. The only new
`main.dart` change passes the existing routing service into the adaptive shell;
it does not replace the file or remove the user's changes. Manual Home Connect
and explicit external-signer Load behavior stay intact.

## Relay health / configured Tor policy

`RelayHealthSession` shares one explicit, in-flight health check across the
privacy inspector, whole-list status check and single-relay menu actions. No
probe starts on construction, scrolling, tab selection or a route change.

* Configured relays are snapshotted immutably. Relay-list, routing-generation,
  routing-service replacement and lost routing installation retire observations.
* Route changes clear displayed results and rebuild the shell's configured Tor
  wording. Late successes/errors cannot restore retired observations.
* Capacity stays held until the old operation settles. Rapid requests cannot
  multiply checks via separate UI entry points.
* UI callbacks carry a context revision. A queued old inspector/menu action
  cannot silently check a replacement relay scope. Removed relays are rejected.
* Incomplete/error results do not become a zero-reachable assertion. Reachability
  is labelled as a **last check**, not a continuously monitored connection.
* The UI says **Tor enabled** rather than treating an enabled preference as
  proof of connectivity. The inspector explains that proxy reachability and a
  working Tor connection are not verified by the setting, preserves fail-closed
  wording for supported in-app connections, and excludes external wallets/apps
  from that claim. This changes presentation, not transport implementation.

The inspector is an opening-time details view, not a continuously refreshed
network monitor. Context revision guards prevent stale Ping actions from
starting new work after its relay/routing scope has changed.

## External Lightning and connected NWC

The external invoice retains its acquisition-time account/recipient/note/relay
and transport context through display, copy and dispatch, including in-place
relay-list edits. Existing one-shot launch behavior remains terminal for true,
false and unknown outcomes. Already copied/scanned/shared invoices cannot be
revoked by MolStr.

The process-wide connected runtime also binds its original relay service;
replacement fails closed instead of returning a coordinator that retains an old
service. It does not create another runtime, journal, reservation or retry path.
Existing explicit review, exact-request-only invoice policy, permanent
reserve-before-publish, unknown-outcome no-retry and read-only recovery remain.
No cryptographic algorithms, invoice/signature rules, request encoding, parser
or journal schema are changed. A payment response is not receipt authority.

## Requested per-note avatar stack / observed amount

Only an explicit **Verify zaps → Check receipts now** action can populate the
existing authenticated single-note receipt session. The check uses the existing
signed, note-bound, provider-authenticated/native-invoice-validated workflow.
Duplicates count once, conflicts are excluded, and refreshing replaces rather
than adds to the previous bounded snapshot.

The first display stage adds overlapping **public request-key avatar
placeholders** (up to four, plus `+N` overflow) and an exact **sats observed**
subtotal. It does not fetch profile pictures or identify anonymous/ephemeral
request keys as human donors. Unique-key count is not payment count or proof of
unique people. Avatar presentation itself is never validation authority.

Account/configured-relay/routing scope is checked before networking, after
awaits, inside freshness checks and on aggregate reads. Non-resumed lifecycle
states, including inactive-only, invalidate evidence and retire the modal.
Closed/replaced modal callbacks cannot renew consent. Evidence expires within
two minutes or sooner on resolver/context changes; late errors preserve prior
cancellation status, and shared verification capacity remains held until settle.

Provider assertions are not independent settlement proof or complete global
zap totals. Failed/empty checks do not assert zero zaps. No persistent running
total, automatic feed-wide provider enrollment, photo lookup, payment-reply-
derived badge or automatic zap notification is enabled.

## Validation of this combined candidate

* **186 Flutter passes across 15 selected isolated serial files**, including
  wallet confirmation, external handoff, receipt display, recovery/crash safety,
  Messages signer consent, build identity, routing, adaptive layout and the new
  12 health-session plus 4 health-shell tests. The final health-shell rerun passed
  all four tests after an import-only cleanup; do not count that rerun twice.
* **15 Python packaging tests passed.** Temporary APK/repeated-certificate output
  is a synthetic fixture, not a new app build/signing identity.
* Targeted Dart analysis of the health session, adaptive shell, privacy pill and
  their two new test files: **no issues found**. Formatting/whitespace checked.
* Exact-base patch verification: forward application, every resulting path
  byte-matched to the candidate, reverse application and a clean restored tree.

**Not a complete new analyzer/full-suite pass.** Full-project and broad analysis
attempts exhausted the sandbox analyzer heap. The committed Messages shell
integration file did not complete in a bounded sandbox run and was stopped;
the broad UI-overhaul file also did not complete its bounded compilation run.
Neither is counted as a pass, and neither test was edited/disabled to conceal
that gap. A later health-widget retry had a compiler-loader failure; a fresh
retry with a lower SDK-local compiler memory cap passed all four tests. The
full analyzer and full Flutter suite still must run on the user's machine.
The base commit's successful 1367/3 result is not validation of this new delta.
SDK-local memory wrappers, test runners and caches are not shipped in the patch.

The earlier wallet-only 855-pass/75-file evidence belonged to its older source
context; it is historical, not a claim that 855 tests were rerun on this tree.
No independent audit, device acceptance, hardware-signer timing or real-payment
acceptance is established by these source checks.

## Next checkpoint

Apply and validate this source delta, review the full summaries/status, then
commit once. No rebuild or reinstall is requested by this patch. A later
explicitly selected combined Dev build may include the Notifications follow-up,
committed UI/account fix and this delta, preserving all Android/Linux data and
signing/channel identities. Begin with no-spend cancel/error/lifecycle/expiry
checks. Any real payment needs separate authorization and known disposable
funds; never repeat an uncertain payment to investigate it.

Profile photos and automatic checking remain separately gated on privacy
consent, bounded shared scheduling/caching, scope/expiry rules and anonymous-
request handling. Do not bypass explicit signer consent or no-retry safeguards
as a shortcut to enabling them.
