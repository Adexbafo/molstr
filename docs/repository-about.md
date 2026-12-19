# Repository About metadata

GitHub's About description is repository metadata, not README content. Committing
this file does not update the About panel.

Recommended description (no release or audit claim):

> Privacy-focused Nostr client for Android and Linux, built with Flutter. User-controlled relays, optional Tor routing, and local-key or external-signer support.

Repository owner: open https://github.com/Adexbafo/molstr and use the gear next to
**About**, paste the description and save. Keep any existing homepage unchanged.

Alternatively, using an already-authenticated GitHub CLI on your own machine
(Fish-compatible; no credentials belong in commands or chat):

```fish
gh repo edit Adexbafo/molstr --description 'Privacy-focused Nostr client for Android and Linux, built with Flutter. User-controlled relays, optional Tor routing, and local-key or external-signer support.'
gh repo view Adexbafo/molstr --json description --jq .description
```

Suggested optional topics: `nostr`, `flutter`, `android`, `linux`, `privacy`,
`tor`. No release, tag, default-branch change or PR merge is needed for About.
