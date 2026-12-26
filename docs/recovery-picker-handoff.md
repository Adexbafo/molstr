# Backup/recovery file selection: bounded foreground handoff

This change is limited to the file-picker integration and its feedback. It does
not change the backup format, cryptographic implementation, identity storage
schema, permissions, app version, wallet behaviour, or layout.

## Single-file contract

Each step uses `FilePicker.pickFile`, not `pickFiles`. The locked Android picker
implements these as single-selection and multi-selection respectively. The
first step selects one encrypted `.molbak`; the second selects its separate
SECRET `.molkey`. Both continue to require an ordinary local path, exact fixed
length, and a bounded `length + 1` read. No unbounded plugin byte-read fallback or
new URI/storage permission is introduced.

## Explicit picker handoff, not restore consent

The shared selection helper observes the lifecycle for one explicitly requested
picker. A native result is not evidence that MolStr has resumed. Before reading
any selected file, it permits at most one second for a monotonic OS return toward
`resumed`, followed by a foreground frame. The timer starts when that picker
returns, not when it opens. No file bytes are read during that wait.

Detachment, movement away from the foreground after the result, loss of focus
after resume, a retired route/context, or expiry of this short handoff rejects
the selection. The same foreground/context checks remain in force during local
file IO. Bytes read by an interrupted selection are cleared before disposal.
The helper never decrypts, imports, writes credentials, retries a picker, or
approves a restore. A timeout requires another explicit user action.

The restore page independently retains its existing two-minute operation/review
limit, credential-generation checks, public `npub` review, one-shot explicit
approval, empty-destination checks, and partial-write stop. The two-minute limit
is not restarted or extended by the handoff. Once a public review exists,
ordinary background/focus loss still invalidates it permanently; resuming never
reuses that approval. The identity service is unchanged.

## Feedback and temporary material

The non-importing test clears stale status when it starts, identifies each file
selection stage, and distinguishes cancellation, invalid/unreadable selection,
interruption, authentication failure, and authenticated recovery. Its messages
never show selected paths, file contents, or private keys.

The backup page still clears temporary in-app backup material on ordinary
hidden/paused/detached events outside an explicit file dialog. When there is no
such material and no operation in progress, it no longer replaces a public
terminal test result with a misleading “Backup cleared” message. This does not
retain private backup bytes or delete/alter exported files.

Both pages ignore queued entry callbacks after disposal or loss of the active
route. The non-importing test rejects changed identity context without reading
credentials or importing a key. Its selected buffers and recovered test bytes
are cleared in `finally`.

## Regression coverage

- Shared helper: single-file invocation, local bounded reads, cancellation,
  invalid size/path/URI, no opening from background, result-before-resume with
  no background file read, monotonic OS return, bounded timeout, new departure,
  post-resume focus loss, and retired contexts.
- Backup UI: two-step success, distinct cancellation/error stages, replacement
  of stale success, preservation of public feedback when no temporary material
  exists, delayed resume, timeout with no automatic retry, disposal, and queued
  entry callback rejection.
- Restore UI: existing explicit approval/empty target/background/partial-write
  tests remain, plus second-file cancellation, invalid recovery-file feedback,
  delayed resume that still requires explicit public approval, disposal, and
  queued entry callback rejection.

These use synthetic local fixtures and mock file pickers/storage. Passing them
is not an Android native-picker integration test, audit, or runtime recovery
acceptance.

## Later bounded runtime acceptance

After separately approved source integration and candidate refresh, repeat the
exported-file recovery test using only the existing disposable identity and its
matching saved pair, with the emulator offline. Confirm single-file selection
returns normally and the final inline authentication result remains visible.
Also exercise cancellation and ordinary backgrounding without relying on stale
feedback. Do not remove the test account or reset data.

Actual identity restoration is a separate test requiring a separately approved
empty disposable target. A signed-out state is not an empty registry. Existing
accounts, legacy credentials, journals, wallet connections, and payment records
must not be cleared, merged, or replaced to make a restore pass.
