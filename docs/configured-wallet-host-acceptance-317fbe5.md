# Configured-Wallet host-widget acceptance checkpoint

## Disposition and evidence level

**PASS: 12/12 existing host-widget cases, owner-executed and owner-reported.** The owner also supplied a sanitized retained-metadata review reporting PASS for all 16 checks below. This closes execution of that allowlisted existing-test slice only.

The reviewer did not access the owner laptop or independently inspect the raw test stream, native build logs or SDK-version log. This record attributes results to the owner's shared completion output and metadata summary; it is not a CI result, security audit, packet capture or installed-application acceptance.

## Fixed provenance

| Item | Value |
| --- | --- |
| Reviewed/tested application source pin | `317fbe532f8d54a4c00c03405bf19785431fce4d` |
| Pinned tree | `73d70d099059955bc8fa8a3ae2742c534f79bb21` |
| Source relationship | Documentation merge over application-bearing `fdf0299cc4aa731267e36efa7fd0bc6b8048287a`; application implementation/version unchanged |
| Application version/package | `0.1.1+101` / `com.rizful.molstr` |
| Existing test allowlist | `test/nwc_wallet_explicit_status_test.dart` only |
| Host runner revision | `hook-context-v3` |
| Runner kit ZIP SHA-256 | `45b3c4510365bfec04252b2c74415657dc8df5b1af84c7737e73537c789c8ba7` |
| Private retained evidence identifier | `continuation-v3-93sb61u2` |
| Reported completion | `PASS`, all 12 existing cases confirmed, 12/12 confirmed PASS |

This documentation checkpoint does not rebuild or relabel binaries. Existing Android/Linux exports retain their **fdf0299** build provenance. Historical broad source-suite results and the earlier restore/handoff/restart checkpoint remain separate evidence; neither was repeated for this slice.

## Bounded host execution

The tests used the existing injected Wallet callbacks and mocked identity, relays and secure-storage map. Synthetic configuration, unrelated-account keys and a fake continuity-anchor sentinel remained fixture data, not owner account/keyring/journal contents. The fixture's advertised payment-method name and 42-sat display test presentation only; they are not funds or spending permission.

The continuation reused the already copied Rust 1.98.1 toolchain. The owner's output reported a **40.4 MiB local cache/launcher copy**, no toolchain recopy/download, and one network-isolated continuation. Native/Dart dependency compilation was part of the host fixture command, not an APK or Linux application-package build.

Two native-hook lockfiles were reviewed: MolStr's helper has 81 public-registry entries, NDK has 90, and their union has 144 distinct name/version entries. The harness supplied selected already-cached archives and metadata, retained offline/locked Cargo guards, and did not relax production parser, TLS, Tor or routing behavior.

A namespace record establishes the harness's reported containment, not a universal assertion about host traffic. The test environment is not a mount/filesystem sandbox and relies on the reviewed fixed tests, mocks, toolchain and private context. SDK-version and raw compilation logs remain retained locally; versions/log contents were not independently audited in the shared summary.

## Existing-case coverage

| Existing fixture scenario | Cases |
| --- | ---: |
| Visible and hidden IndexedStack configuration restore | 2 |
| Reveal/remount without starting status checks | 1 |
| Explicit local context reload without a wallet check | 1 |
| Explicit two-mode read, advertised balance, responding-mode persistence and no periodic refresh | 1 |
| Duplicate callbacks while a status action is in flight | 1 |
| Late response after focus loss; no stale mode write/balance continuation and no reload retry | 1 |
| Queued old callback does not acquire fresh consent after context reload | 1 |
| Focus loss during the final identity read prevents wallet requests | 1 |
| Silent stored-connection replacement before request and during info read | 2 |
| Wallet mutation generation retires a queued action | 1 |
| **Total existing cases** | **12** |

The PASS is limited to assertions actually present in the pinned file at injected widget/mock-storage boundaries. It does not create additional counter assertions, full native-storage mutation traces or proof of real socket behavior. A successful read or saved compatibility mode is not payment authorization or continuous monitoring. Connect/save/probe, local reload and disconnect remain distinct operations.

## Retained-metadata review

The owner supplied a read-only summary reporting these **16/16 checks true**:

1. Source commit and tree match the pins.
2. Runner revision is `hook-context-v3`.
3. Overall result is PASS.
4. Exact test file matches the allowlist.
5. Twelve uniquely named cases have successful, unskipped completions.
6. Unexpected non-loading test count is zero.
7. Exported tracked application source is recorded unchanged.
8. Namespace record reports a new user/network namespace with loopback only.
9. No host firewall/proxy/VPN change or external-route/forwarding configuration is recorded.
10. Cache inventory records the 144-version locked registry union.
11. Toolchain recopy is false.
12. Owner Rust settings/credential copying is false.
13. Network downloads are recorded false.
14. Cargo build guards include `--locked` and `--offline`.
15. The one-shot marker matches this attempt, source and PASS state.
16. The retained widget command ends with the exact allowlisted arguments.

These are owner-shared record checks, not independent observation of every underlying operation. The approved command tail was `test --no-pub --reporter json --concurrency=1 --timeout 60s test/nwc_wallet_explicit_status_test.dart`.

### Evidence-file SHA-256 values supplied by the owner

| Record | SHA-256 |
| --- | --- |
| Continuation `result.json` | `9d5016b1c854272d61258388fbf06977ee1423ec02d773f842ed1a0bb9f4b20b` |
| `continuation-receipt.json` | `cf4a31eb09b6969e277b8cd2da6f65d3acd838e1bb416d7d972a434e5a855976` |
| `network-isolation.json` | `a1020c54c0ad510f0171386d55b145ac608942950861b08f1e604acb185f6f72` |
| Parent `offline-hook-continuation-v3-once.json` | `587c5159e1416a958b31160d0160461ec206b606561068b8616f494eea2085f2` |
| `widget-tests-command.json` | `35ffcbe05c0570beb51c4bb868c9c44502ec55c0c4064d3a8e5d7f9fc8bf5dcd` |

Raw records remain private. Hashes identify the bytes the owner reviewed; they are not signatures, remote attestations or substitutes for the evidence-level limitations above.

## Setup blocks resolved without application changes

- Initial local Git inspection could not resolve the pinned merge. A separately approved targeted fetch supplied it and verified commit/tree with current HEAD unchanged.
- V1 hid the existing Rust tools through its minimal PATH. No case result was confirmed.
- V2 supplied explicit private Rust homes, but the native hook retained only PATH/HOME/TMPDIR. Rustup attempted a channel lookup, and deliberate network denial blocked it. No case result was confirmed.
- V3 restored private Rust/Cargo context at the executable boundary and conventional private HOME locations, covered both hook lockfiles, reused the disposable toolchain and retained network denial. It changed harness setup, not application/dependency source.
- The 57 helper-guard checks were preparatory tooling evidence, separate from the 12 application widget cases.

## Preservation, exclusions and next gate

Keep the prior blocked records, continuation records/logs/receipt and one-shot marker. Do not delete/reset the marker or rerun solely for cleaner evidence. Generated disposable Dart/native outputs may have changed during authorized compilation; recorded parent results/logs and tracked application source were preserved.

No production source correction, release-application build/install, emulator/phone operation, real-wallet connection/read, payment, journal adoption, owner keyring migration, main merge, tag or publication is accepted by this checkpoint. Earlier populated restore targets, normal Linux installation and retained recovery material stay outside scope.

Additional standalone idle-without-check coverage and expanded direct-mode success/refusal/error/redaction/context cases (plan L4 and S8–S10) remain **NOT RUN as new/strengthened cases**. Native transport, real-shell startup, native secure-storage behavior, installed-APK Wallet acceptance, signing/payment authority, settlement, full migration and release readiness remain **NOT ESTABLISHED**.

Any further assertions, implementation or runtime acceptance require a separately bounded approval. Committing this document does not authorize more tests, builds, device actions, a PR, merge or publication.
