# NWC connection, status and disconnect context

Source-only increment based on `field-hardening-0.1.1` at
`c9c95098e20d221cef4cca86e35458dc9d2b352f`.

## Reviewed authority

Lightning wallet operations now capture the identity service and its mutation
generation, account key/type, wallet generation, relay service/list, installed
routing context, page revision and a two-minute monotonic review window. The
loaded wallet view also retains its owning account/context. A freshly captured
account must match that owner before connection, status or disconnect work.

- Busy state is set before the first await, including disconnect confirmation
  and status checks. Captured button callbacks cannot queue duplicate work.
- Initial restore, probes, both approval dialogs, final account reads, status
  responses, encryption persistence and balance continuations recheck context.
- An account A→B→A change, wallet mutation, dependency replacement or changed
  relay list cannot restore old authority. Relay lists are copied, so in-place
  mutation is detected too. Read-only status responses cannot persist a mode
  for a replacement wallet or be attributed to a replacement account.
- Disconnect is bound to the **originally reviewed account**, never whichever
  account happens to be active after approval. Its dialog displays the account
  and wallet service public keys, not the NWC secret. The exact stored connection
  (service key, secret, ordered relays) is rechecked before and after review.
- Leaving the resumed lifecycle state during a pending operation or while a
  connection string is entered retires that context permanently. Both dialogs
  disable approval when notified of retirement; every approval callback also
  synchronously checks generations/context, even if captured before a rebuild.
  Generation changes without a UI notification are still checked at callbacks
  and after awaits; this is not a claim of continuous storage observation.
- Retirement clears the entered string and hides stale wallet status. Cancel
  remains available. **Reload wallet context** explicitly reloads current
  configuration and starts a fresh page revision; it does not reset credentials
  or the safety journal. Old callbacks/completions cannot retire or mutate the
  new revision. Reload waits for credential/account mutations to finish.

This is deliberately local configuration consent, not payment approval. A
verified service-information event still does not prove a working wallet.
The existing opt-in unverified-save choice and read-only compatibility checks
remain; no automatic payment or new payment retry is introduced.

## Serialized storage boundary

All explicit mutations through `NwcStore` share a process-wide queue, across
instances and accounts. Their credential fence still invalidates synchronously
before any await and again on completion/failure, including queued mutations.
Reads remain non-destructive and do not use the write queue.

The wallet page uses generation- and context-checked `saveReviewed`,
`clearReviewed` and `saveEncryptionReviewed` operations. They refuse admission
if another mutation is pending, the generation is stale or the review is no
longer current. The context is checked again immediately before the first
storage write/delete. The URI+mode pair in a reviewed save, and the two deletes
in a disconnect, cannot interleave with a later `NwcStore` writer. A failed
operation releases the queue rather than poisoning future explicit work.

**Admission is the boundary, not cancellation or rollback.** Once the first
storage operation begins, its originally bound account may be changed even if
focus/account context changes afterward. The paired operation finishes or
reports its storage error; it never retargets the new account, rolls back,
automatically deletes credentials to repair a failure, or starts status work
for a stale context. Late UI results are discarded. The user is warned that
storage may already have changed and should inspect the original account.

This is not an OS transaction: storage errors may leave partial URI/mode state.
It does not serialize another process or an external secure-storage writer.
A final connection reread can detect an already changed value, not guarantee
protection against an external writer racing after that read. Explicit callers
that use separate legacy `save` and `saveEncryption` calls still have separate
serialized operations, not one cross-call transaction. The wallet UI uses the
paired reviewed operation.

## Automated tests

`test/nwc_wallet_confirmation_context_test.dart` covers 29 widget cases:
account switches including A→B→A, wallet/service/list replacement, focus loss,
stale dialog callbacks, duplicate buttons, held final identity reads, exact
connection rereads, late probe/restore/status completion, explicit reload,
post-admission context change, cancellation and the normal bound disconnect.
It uses disposable storage plus existing read-only probe/status hooks, with no
live wallet. The continuity-anchor sentinel and other account are preserved.

`test/nwc_reviewed_mutation_test.dart` covers 14 store cases: both encryption
modes, each reviewed mutation's admission checks, pending-writer rejection,
serialized clear/replacement and save/clear interleavings across instances,
queue recovery after failure, partial-state reporting and invalid-input refusal.
The previous malformed-read preservation tests remain unchanged.

## Unchanged and deferred

Payment coordinator execution, permanent reservation/continuity files and
anchor, no-retry/unknown-outcome classification, Amber signing, encryption
algorithms/defaults, URI acceptance and network implementations are unchanged.
The connected-payment sheet's legitimate post-dispatch Amber focus transition
is not cancelled by this wallet-configuration page. Disconnecting locally does
not revoke the remote credential, cancel an already sent payment, release an
attempt reservation or make an uncertain payment safe to repeat.

Monero profile editing/handoffs, Support Lightning QR/copy-only behavior,
Android channels and Linux identity/shared-data warnings are unchanged. No app
build, installation, live payment, migration, data reset or release is part of
this increment. Physical Android/Linux/Amber/Orbot acceptance remains a future
explicitly authorized checkpoint.
