# Cold Home connection and Notifications synchronization increment

Base: `caf11973d2a00bf32282f300015fa3e04aeb2251` (`field-hardening-0.1.1`).

## Device reports and limits of this investigation

The latest Linux report is **first Connect fails after normal close/reopen while controls remain responsive**. Android first Connect/navigation/reopen checks passed. Linux can receive an OS alert before Home Connect, but Notifications may remain empty until a manual refresh. Android account switching into Amber requires explicit Load messages.

The changes below repair controlled, demonstrated failure paths. They do **not** establish that every intermittent device failure has the same cause. Device acceptance remains open until the updated candidate is built, installed without a data reset, and retested. Keep the desktop sidebar/layout and existing accounts, messages, preferences and wallet/journal data.

## Home: reconcile existing phase budgets

`fetchFeed` gave `_queryRelayFilters` four seconds for WebSocket readiness **and another four seconds for collection**, but its outer fan-out deadline was six seconds. On a cold connection the outer deadline could therefore discard an otherwise valid result, including events already received, and report that relay as failed.

The loopback regression fixture delays readiness by three seconds and EOSE by 3.3 seconds. Each phase is inside its original budget. At the base commit the cold request fails with the six-second outer timeout; a subsequent warm request succeeds. The candidate lets the original bounded phases finish.

Only Home's feed fan-out outer deadline changes, from six to nine seconds (both four-second phases plus scheduling/cleanup allowance). Existing per-phase limits, quorum cancellation and Tor budget of at least 26 seconds are unchanged. No reconnect loop, automatic retry, automatic Home start, relay fallback, routing-policy change or validation change is introduced. An unresponsive HTTP upgrade still fails at the original four-second readiness deadline and is attempted only once.

Tests: `test/home_cold_connection_test.dart`, plus existing Home responsiveness/manual-start/stability tests and relay/Tor integration tests.

## Notifications: display received events instead of waiting for another query

Previously the live callback incremented unread and scheduled a separate network query. It did not insert the verified event into the list. The later query replaced the list, even if it was empty or unavailable. Repeated live events also reset the two-second debounce, and a reload could obsolete an in-flight history request.

The candidate:

- Merges a verified live event into the view's state **before** incrementing unread, without waiting for another relay round trip.
- Retains already-observed events through empty, unavailable or throwing queries. This is an observed activity list, not an authoritative remote snapshot or an absence proof.
- Deduplicates/collapses with the existing helper, sorts and caps the retained list at 100 events. Existing spam/self/contact-list/zap rules remain in effect.
- Checks the event kind and exact recipient tag for the current viewer before admitting live or queried activity to this list. Canonical verification and routing checks remain at their existing ingress layers.
- Uses a fixed two-second reload window so continuous activity cannot postpone enrichment indefinitely.
- Coalesces reloads behind one in-flight load rather than repeatedly invalidating it. Errors release loading state; profile enrichment failure does not hide activity.
- Clears page state, closes live subscriptions, cancels reload timers and fences old async results when the account, selected relays or relay-service instance changes. No other account's list is reused.
- Shows a refresh-failure notice alongside retained rows instead of hiding those rows behind a full-page relay error.

Tests: `test/notification_live_sync_test.dart` uses a real loopback WebSocket and the unchanged canonical live ingress. It covers immediate display, empty-result retention, failed/throwing reloads, coalescing, sustained bursts, account changes, unrelated-recipient rejection, retryable empty-state errors and profile failure. The immediate-display case fails against the base production page and passes with this increment.

Messages and Notifications subscribe independently from Home, so Home's manual-connect state is not a global network-disconnected indicator.

## OS alert destination

Message-only alerts now carry `molstr:messages` and select Messages. Interaction alerts retain the existing `molstr:notifications` payload. Mixed grouped alerts keep Notifications as their primary destination. Known legacy payloads remain supported; unknown/missing payloads do not navigate.

Selecting Messages only navigates: it does not invoke Load messages or a signer operation. The earlier all-alerts-to-Notifications behavior is a concrete routing defect, but we have not established whether the user's particular empty-list report followed a message-only alert tap.

Tests: `test/system_notifier_test.dart` checks payload selection and actual tap-dispatch callbacks as well as the existing unread-delta decisions. Native Android/Linux notification-plugin delivery still needs device verification.

## Amber: explain explicit loading, preserve consent

A newly selected external-signer account now explicitly explains that Load messages checks that account's relays and that its signer may request decryption approval. No automatic background inbox load, unsolicited Amber prompt, expanded signer permission, new decryption behavior or cross-account plaintext cache is introduced.

`test/amber_message_load_test.dart` adds a keyed account-switch check: no hidden query/prompt, clear visible instruction, and an explicit Load can query an empty inbox without requesting decryption. Existing remembered-permission, rejection, prompt-budget and account-change fences remain tested, as do remote-signer explicit loads.

## Validation commands

From a checkout with dependencies available:

```sh
flutter analyze
flutter test --concurrency=1
python3 -m unittest discover -s tool -p 'test_*.py'
git diff --check
```

No wallet/journal code, canonical event-verification algorithm, cryptographic primitive, native app identity, package signing, data-directory handling or desktop layout changes belong to this increment. No keyring clearing, account removal, payment retry, journal mutation or production-network fixture is required for these tests.

## Ancillary crash-fixture liveness repair (test-only)

The first complete-suite attempt exposed an unchanged fixture race at `expect(child.kill(SIGKILL), isTrue)`. The worker's `pause` awaited an unresolved Future, which does not itself keep a standalone Dart VM alive before any loopback server/socket exists. Thus READY could be followed by normal exit before the parent delivered SIGKILL.

Evidence: the unmodified base fixture file passed its isolated run, but a controlled 100 ms interval after READY reliably reproduced the false `kill` result. With a strengthened liveness assertion against the base worker, the same control observed exit code **0**, not a crash. The worker/test/payment-source bytes were unchanged from `caf1197` when the original failure was observed; it was not caused by the connection/notification implementation.

The increment gives this **test worker only** a periodic keepalive while intentionally paused. The existing crash test now additionally checks that the worker remains alive for 100 ms after READY, then retains the actual SIGKILL, nonzero-exit, recovery, wallet-match, duplicate-refusal and fake-event assertions. It still kills a live worker at the requested boundary; no assertion is skipped or weakened. All nine crash/recovery cases pass with this repair. No production payment, journal, wallet or recovery implementation changes.

The sandbox's first monolithic Flutter invocation subsequently stalled in compiler heap evacuation after 955 passes, three existing skips and the fixture failure described above. It was stopped and is **not a passing full-suite result**. A complete-manifest batched attempt also hit the resource guard; an isolated app-root test compilation then explicitly exhausted the SDK-local 1024 MB frontend heap. No app-root functional pass is claimed from those attempts, and no test was disabled to hide the limit.

Validation here therefore uses the clean full-project analyzer, controlled negative/positive reproductions, selected regression/safeguard files in isolated serial processes, and Python packaging tests. The standard complete Flutter suite above is still required on the user's machine before commit/build. SDK-local memory wrappers, logs and sandbox runners are not included in this source patch.
