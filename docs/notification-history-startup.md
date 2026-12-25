# Notifications history on tab activation

Base checkpoint: `dff188ced03f3ccf583af28b1c3868897b858af8`.

## Device result motivating this increment

The user confirmed Android first Connect/reopen, Linux first Connect in the reported attempt, and responsive controls on both platforms. Android notifications worked. Linux Notifications still required a manual Refresh and showed “No relay responded.” Amber messages did load after an explicit tap; the concern was repeating that manual step after account switching, not a failed decrypt.

This increment addresses Notifications history startup. It does not change Home manual Connect, desktop layout, external-signer loading/permissions, accounts, storage, wallet/journal/recovery behavior or native alert routing. It is a source candidate, not device acceptance.

## 1. Correct the remaining read-query deadline mismatch

Home's corrected outer budget in dff188c did not cover `queryEvents` / `queryEventsMulti`, which Notifications uses for history. Those general reads allowed four seconds for WebSocket readiness and four more seconds for collection, but only six seconds for the containing fan-out future. A healthy cold result could be discarded before collection ended.

The new loopback fixture uses a three-second readiness delay and 3.3-second collection delay, with an authentic historical mention delivered before EOSE. Both phases fit their original limits. Against unchanged dff188c, both the single-filter and multi-filter cases report no responding relay at the six-second outer deadline. The candidate completes both phases and retains the exact expected event ID in one query, without a retry or Refresh.

General query fan-out now uses a nine-second outer bound, matching the existing Home allowance. The original four-second readiness and collection bounds, Tor's minimum 26-second outer allowance, quorum cancellation, URL/routing policy, filter limits and canonical validation are unchanged. This is a shared read-query correction, not a Notifications-only transport fork; other consumers of `queryEventsMulti` use the corrected budget too. No publishing, payment authority or absence-proof rule is changed.

Negative/bounded cases remain tested: an unresponsive upgrade still fails at the original readiness phase limit; a missing EOSE remains bounded and retains already-received valid activity; tampered content is rejected by the unchanged canonical verifier. This does not make an offline or unavailable relay reachable.

## 2. Make history follow actual Notifications selection

In dff188c the `IndexedStack` mounted Notifications while Home was selected. Notifications immediately queried history in the background. Selecting Notifications later did not itself load history, so a failed startup query could leave the user facing an error until explicitly pressing Load/Refresh.

The shell now passes the Notifications destination's active state, as it already does for other visibility-aware pages. The page:

- Defers its initial history query until it is actually selected.
- Requests history on each later transition into Notifications, including after a previous failed load. This is a read tied to user navigation, not a timer-based retry loop.
- Reuses an already-pending history load rather than issuing a duplicate merely because the user switched away and back.
- Keeps the existing live subscription running while hidden; verified current-account live rows and unread activity still update before any Home Connect.
- Defers live-triggered history/profile enrichment while hidden. Selecting the tab fetches history then; received live rows remain visible through an empty or failed response.
- Cancels queued enrichment timers when leaving the tab, while allowing the current request to finish under the existing account/relay/generation fences.

The existing bounded merge, recipient check, spam/self/contact-list handling, OS destination mapping and account-change clearing are retained. No Home request, signer/decrypt request or payment operation is triggered by this visibility flag.

## Tests

`test/notification_query_deadline_test.dart` adds five loopback cases: cold single-filter history, cold multi-filter history, unresponsive upgrade, missing EOSE, and tampered event rejection.

`test/notification_live_sync_test.dart` adds six view cases: defer hidden history until selection, retain hidden live activity without background history requests, reenter after failed history without manual Refresh, no duplicate pending query on return, initial history with no live event/Refresh, and recovery via live activity after a failed initial history query. Its previous eight live merge/coalescing/account/error tests remain.

A negative control which omits only the activation-triggered read fails the reentry case at the expected request-count assertion (one old query instead of the required second query). It is not part of the patch. The unmodified dff188c relay source separately fails both new cold-query cases; the three bounded/validation cases already pass there.

Run the normal complete checks before committing/building:

```sh
flutter analyze
flutter test --concurrency=1
python3 -m unittest discover -s tool -p 'test_*.py'
git diff --check
```

These tests use disposable fixture keys and loopback relays, not the user's profile, private chats, public relays or real wallet. No dependency upgrade, keyring operation, account reset, journal mutation, release signing or native-hook bypass is needed.

## Device acceptance still required

After a validated, committed build, open Notifications from another tab without pressing Load/Refresh and verify historical activity appears. Repeat after normal reopen. With fresh test activity while another tab is selected, verify unread/live rows and native alerts still work; a private-message-only alert still selects Messages, while interaction/mixed alerts select Notifications. Do not treat a message alert as proof that interaction history should contain a row.

If a read fails, leave and reenter Notifications after connectivity is available and confirm a new bounded read occurs without pressing Refresh. A failure while remaining on the page does not start an automatic retry loop; manual Load is still available. Keep real connectivity failures distinguishable from an empty successful query, UI responsiveness, or missing data. Preserve accounts/settings/chats and record exact redacted errors rather than clearing data or changing relays to hide a failure.
