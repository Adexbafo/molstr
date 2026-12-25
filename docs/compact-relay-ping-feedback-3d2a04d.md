# Compact privacy-sheet relay-ping feedback — 3d2a04d follow-up

## Observed candidate defect

On the owner's Android 16 x86_64 disposable emulator, release candidate 0.1.1+101
from merge 3d2a04da2319cf11b72eef3f51d6a7826a79765f successfully measured relays.
However, tapping Ping relays in the compact privacy sheet appeared to do nothing.
Dismissing the sheet exposed the completion snackbar on the underlying screen.
The defect is hidden/insufficient feedback, not evidence of a dead callback,
failed transport or an Android-native-only bug. This layout applies at widths
below 600 logical pixels; the owner noticed it on Android.

The already-exported candidate APK SHA-256 is
b8b5e084a0422a488699b1c04728da8a1a630eea470459ae5101a956645ab6a6.
This source patch does not alter/relabel/rebuild/reinstall that APK or claim that
its observed feedback defect has been corrected in the running candidate.

## Bounded correction

Only compact privacy-sheet presentation changes. The sheet observes the existing
RelayHealthSession and shows:

- Progress text/spinner and a disabled Ping control during the admitted check.
- An inline last-check reachable count or the existing safe failure message.
- A context-changed notice with disabled Ping when the captured relay/routing
  scope becomes stale; close/reopen is required to obtain a new display scope.
- A semantic live region for the feedback text and scrollable large-text layout.

The sheet captures the relay list/revision at opening. A captured button callback
also rechecks current scope and session capacity at invocation. Shell relay-list
updates retire the session during owner builds as before; a small post-frame
presentation notification refreshes an open modal without notifying during build.
Notifications do not initiate checks. Route notifications continue to use the
existing session's invalidation behavior. Listeners detach when the sheet closes.

No transport, relay-health service/session admission, timeout, URL/routing policy,
network permissions or background-probing code changes. The existing explicit
callback remains the only trigger. Opening/rebuilding/reopening the sheet does
not start I/O. An open/reopened sheet may display the progress/result of an
already explicitly admitted check on the same session; it does not start another.
Existing capacity stays held until admitted I/O settles. Dismissing a sheet does
not promise cancellation or rollback. The existing underlying completion snackbar
is retained; it is no longer the compact sheet's only feedback.

The >=600-width dialog receives no new feedback bindings, and expanded desktop
status-pane layout/control behavior remains unchanged. No Linux layout overhaul,
account/identity work, wallet-provider traffic, signing permission, journal/data
cleanup, key/configuration/version/package change or automatic network check is
included. Failure feedback does not reveal arbitrary exception text.

## Regression scope and limits

Two synthetic widget reproductions check visible progress and completion INSIDE
the open compact sheet; both fail against the baseline production source.
The final 14-case new fixture also covers no automatic probes on opening/reopening,
duplicate/captured callbacks, inline failure and explicit retry, zero reachable
results, route and relay-list retirement, reopening during an admitted check,
disposal during I/O, retained desktop presentation, empty lists and large text.
Mocks are synthetic; no real relays/wallets/accounts are contacted by these tests.
The handoff records the selected preservation/analyzer/Python evidence separately.
No complete-project suite or new physical-device result is implied.

Existing passing candidate observations (version/release identity and native
BOLT11/hybrid/SQLite self-tests) remain valid for their observed scope, but do not
prove this new source correction, native ARM64 execution or complete release
acceptance. No full-app migration, normal Linux keyring/data testing, public
ARMv7 compatibility or release approval is obtained by this patch.

## Integration gate

Apply only to clean exact merge 3d2a04da2319cf11b72eef3f51d6a7826a79765f, baseline
tree 717d9cdc52ce3774c9923c6c5f243b5dd7a5175f. The owner currently has a detached
candidate checkout there. Source/test-only approval does not create a branch,
commit/push or edit the closed PR #1. After the local source gate, separately
approve a correction branch/PR into develop, review and integration. Any candidate
refresh, version/build decision and emulator install requires separate approval;
never silently replace an exported artifact under its old checksum/source label.
