# Native live-event responsiveness and Home Retry feedback

## Report and scope

Device checkpoint `42d82303abff5e469ae80d19f01b9e2a50a34864` received a user report of Linux input unresponsiveness and intermittent first-Connect failure followed by successful Retry. Android worked well in that user's testing. The desktop layout is deliberately retained; it is not replaced with a phone layout.

The earlier `2539b79` source has the same Home/network/shell/native Linux implementation. A source comparison therefore does not establish which intervening change, data workload, native environment or timing condition produced the reported regression. One terminal-launched device run loaded after a single Connect click while controls remained unresponsive. Its aggregate debug summary showed timeouts, socket failures and later populated feed/profile results, but did not identify request ownership or the UI thread's stack. Neither success in that run nor this source change establishes device acceptance.

This increment removes an identified UI-isolate blocking path and corrects independently reproduced Retry feedback. It is a candidate for on-device regression retesting, not a claim that every source of jank or first-connect failure has been resolved.

## Live-event work

Messages and Notifications can have live subscriptions while Home is displayed. The live socket handler previously called `NostrEvent.fromJsonVerified` synchronously. JSON/frame/event admission checks remain in place, but canonical event/hash/signature verification now runs through Flutter `compute` on a native worker isolate.

No signing algorithm, signature implementation, accepted event format, cryptographic parameter or authentication rule changes. This is execution placement of existing validation, not reduced validation or trusting an unverified event.

Each relay stream uses asynchronous mapping so it admits only one frame to its handler at a time. One per-subscription completion tail serializes expensive verification across that subscription's relay streams. There is at most one worker verification in flight per `LiveSubscription`, including across close/restart; a separate subscription may have its own worker. This is not a global two-worker limit, a complete transport-memory bound, or a guarantee that a flooding peer cannot consume network resources. Stream/socket implementations can buffer data while delivery is paused. Native Android/Linux isolate behavior is the target; web `compute` has different execution semantics.

Queued work checks socket ownership and the captured routing service/generation before starting. Completed worker results check those conditions again before deduplication or observers. Closing, restarting, replacing the routing service, or changing routing cannot grant an old result authority in the replacement context. A running worker is not recalled; its obsolete result is discarded. The serialized tail is released even if validation or an observer fails.

Invalid events do not enter the verified-ID set. A later authentic event with the same claimed ID remains admissible. Duplicate authentic deliveries are emitted once under existing bounded deduplication behavior. Per-relay delivery order and existing reconnect backoff remain intact. An observed stream completion/reconnect uses existing lifecycle behavior; this does not promise knowledge of an unseen remote disconnect while the stream is paused.

Small frame decoding/shape/admission checks still run on the UI isolate. This change does not claim all parsing/rendering/worker-startup costs disappear. Nor does it cancel other startup work or defer existing background features.

## Home feedback

When there is no previously readable feed, an explicit pending Retry now shows the current status and a progress indicator instead of leaving a completed-failure message with a disabled Retry button. A second failed attempt returns to failure without falsely saying a readable feed was retained. A refresh of a successfully loaded feed still preserves the readable cards and scroll position during a pending/failed refresh.

This feedback defect also reproduced at `2539b79`; it must not be misrepresented as the newly reported first-connect regression's established cause. No automatic Home connection, automatic retry, relay-list rewrite, larger timeout or routing fallback is introduced.

## Tests and acceptance boundary

New Home tests exercise the real Home/adaptive-shell/runtime-identity widgets with a simulated relay and inert other-tab bodies. They cover manual startup, first-click dispatch, theme/frame state continuity, navigation during Connect/Retry, visible pending Retry, repeated failure, and explicit recovery. This harness is not full application startup or a hardware performance benchmark.

New live-subscription tests use real loopback WebSockets, disposable signed events and the unchanged canonical validation. Cases include ordered delivery; invalid signature followed by authentic delivery; malformed/wrong-subscription/oversized/invalid-ID rejection; cross-relay deduplication; observing event-loop activity while verification is pending; close/dispose/restart fences; route-generation and routing-service replacement; and observer exceptions not poisoning later verification.

Route tests use only local fixtures, including an unavailable SOCKS endpoint that must fail closed. No external wallet, production credential, payment or provider request is needed.

Keep existing Home stability, relay routing/security, Tor, ingress, message, notification, wallet confirmation and recovery regressions in the validation set. Full local analyzer/tests and later device checks remain required. New test fixtures do not establish root-cause attribution, GTK/keyring compatibility, complete workload performance or production payment acceptance.

## Unchanged boundaries

- Desktop sidebar/adaptive layout, Android layout and visible Dev identity stay intact.
- No dependency, version, app ID, native runner, packaging or signing change.
- No journal/continuity-anchor, credential migration/reset or data cleanup.
- No changes to payment dispatch, review/approval, signer permissions or post-dispatch continuity.
- No network fallback, URL-policy relaxation or automatic Home connection.
- Source application alone does not update either installed device binary.

## Device retest after an approved build

Use the same existing disposable Linux profile, relays and route; do not run old/new candidates concurrently. Verify settings/accounts/messages/wallet configuration survive. With no payment or journal initialization, check that Settings/Wallet navigation and Cancel react during startup, first Connect and Retry. Record actual first-attempt outcomes separately from input responsiveness. Repeat normal close/reopen, check old data, and exchange a fresh disposable text/image with Android. If a freeze remains, keep the report open rather than claiming a pass because notes eventually appeared. Do not clear data or weaken validation to improve a test result.
