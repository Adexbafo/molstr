# Connected-wallet review lifetime

Source-only increment based on `field-hardening-0.1.1` at
`2b7b478e8028b911869c127bd72291c7c659ce9b`.

## Boundary

Before an attempt is dispatched, a non-resumed application lifecycle notification
expires an opted-in or in-progress connected-wallet review permanently. Returning
to the foreground cannot restore its consent, pending account-read continuation,
journal-initialization approval or final payment approval. The user must cancel
any remaining dialog, close the sheet and explicitly begin a new review.

Both dialogs observe retirement, explain that the review expired and disable
approval. Their callbacks also check the original context synchronously, so a
callback captured before retirement cannot approve after it. Existing recipient,
service and routing retirement also invalidates these dialog approvals.

The dispatch boundary remains the synchronous transition to `_spent` immediately
before coordinator execution. **After that boundary**, inactive/paused/resumed
transitions do not expire the review or cancel the action: Amber can legitimately
open its signing activity. The existing detachment, disposal and context-change
cancellation behavior remains. Cancellation cannot recall a request already sent;
the coordinator must finish classifying the outcome. The UI stays single-use.

No payment coordinator, journal schema, continuity anchor, wallet credential,
signing, invoice validation, transport or retry policy is changed. There is no
new reset, migration, automatic request or automatic retry.

## Automated coverage

- `test/connected_zap_sheet_test.dart`: each lifecycle path through inactive,
  hidden, paused and detached expires consent and a pending identity read;
  stale review callbacks remain unusable after resuming. Existing context-
  replacement, in-place relay mutation and routing tests remain in place.
- `test/connected_zap_confirmation_flow_test.dart`: a single workflow uses the
  real process runtime, native checks and a real disposable SQLite continuity
  journal. It rejects stale initialization/payment callbacks, permits fresh
  explicit initialization, fences an interrupted final account read, and keeps
  a dispatched coordinator attempt active across inactive/resumed. A deliberately
  unavailable signer then stops it before network/payment operations. The test
  checks that no network client was created and the continuity anchor is intact.

The workflow is intentionally one test: it owns one process-wide runtime and
journal without a production singleton-reset seam or journal deletion between
stages. Secure storage/path-provider access is redirected to disposable fixture
state; profile and identity inputs are local fixtures. This is not a live payment
or a physical Amber/Orbot test.

## Next approved device checkpoint (not performed by this patch)

Use only the already-approved test installations and preserve their data.
Do not initialize/reset an existing wallet journal just to exercise a dialog.

1. With no payment initiated, opt in to connected-wallet review, switch away and
   return. Confirm that the sheet requires closing and a fresh explicit review.
2. On a genuinely new disposable installation only, interrupt initialization
   confirmation. Its approval must disable; Cancel must still work. Do not delete
   existing journal/anchor state to manufacture this scenario.
3. Without approving payment, interrupt final confirmation and return. Approval
   must stay disabled; cancelling and closing must not send a request.
4. At a separately authorized controlled-payment checkpoint, verify the legitimate
   Amber signing transition still works after dispatch. Backgrounding is not a
   cancellation/failed-payment signal. Never repeat an uncertain payment; inspect
   wallet history and keep the permanent attempt reservation.

No build, installation, real payment, data clearing or release is authorized by
this source patch itself. Existing Android channel separation, Linux shared-data
warnings, Support Lightning QR/copy-only behavior and other wallet handoffs are
unchanged. Device acceptance remains outstanding for this increment.
