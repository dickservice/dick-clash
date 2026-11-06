# DickClash restoration handoff

Snapshot date: 2026-11-06 UTC

This repository is the code-and-evidence handoff for the DickClash APK/AOT
restoration work. It is not a claim that the application is 100% restored.
The source tree, tests, restoration reports, and the nested Clash.Meta changes
are intended to be recoverable after rebuilding the OpenClaw workspace.

## Rebuild the source snapshot

```sh
git clone https://github.com/dickservice/dick-clash.git
cd dick-clash
git submodule update --init --recursive
```

The nested core is pinned by the outer repository to the restoration commit in
`dickservice/Clash.Meta`. The `.gitmodules` entry uses HTTPS and the `main`
branch so a fresh checkout does not depend on the old SSH-only upstream URL.

## What this snapshot preserves

- The five outer-repository commits that were ahead of the previous
  `origin/main` checkpoint.
- The current uncommitted Flutter, Android, Go wrapper, Rust/QuickJS bridge,
  documentation, test, and tool changes that were present in the workspace.
- The nested Clash.Meta source changes and restoration tests, committed in the
  dedicated `dickservice/Clash.Meta` repository and referenced by the outer
  gitlink.
- Restoration reports under `reports/`, focused tests, and the repository
  learnings under `.learnings/`.
- This document, which records the recovery boundary and prevents a clean
  checkout from being mistaken for a completed parity audit.

Build output is intentionally not part of the source snapshot. Files such as
`build/`, `.dart_tool/`, generated native libraries, and locally produced APKs
must be rebuilt from the checkout. The original APK, decoded APK trees, AOT
disassembly, and large verification directories remain workspace evidence and
are not implicitly recreated by a GitHub clone unless separately archived.

## Current restoration boundary

The repository contains substantial source and regression-test work across the
Dick Service flows, JavaScript runtime contracts, Android lifecycle/JNI paths,
Go configuration/core contracts, and selected transport/TLS behavior. The
reports distinguish source-level restoration, static original-binary evidence,
host fixtures, and actual device/runtime evidence; those categories must not be
collapsed into one completion percentage.

Known open boundaries include original signing-key/update compatibility,
complete dirty-APK provenance, full original runtime/device parity, connected
account/payment/VPN behavior, exact wire-level TLS parity, and the remaining
JavaScript retained-runtime contracts. Read the latest `reports/restore-*.md`
and `reports/apk-full-diff-20261023.md` before starting new work.

## What Git cannot restore

This snapshot does not recreate OpenClaw runtime state: session transcripts,
subagent ownership, active processes, cron/watchdog state, private memory,
SSH inventories, or uncommitted files outside this repository. Those are
operational state, not project source. After a rebuild, use this document and
the committed reports as the source of project context, then independently
recheck the current checkout and do not infer that historical workers are
still running or that an old status ledger is live.

The public repository also deliberately excludes credentials, private APK
distribution material, and build artifacts. A missing local evidence file is
not evidence that the corresponding restoration question was solved.

## Verification rule for continuation

Before making new restoration claims:

1. Record the outer and nested commit IDs and inspect the worktree.
2. Read the relevant restoration report and its stated original-evidence
   boundary.
3. Re-run only the focused tests that are executable in the rebuilt
   environment, recording blocked prerequisites separately from failures.
4. Keep static evidence, host-fixture results, and Android/device results
   labelled as different evidence classes.

The repository is a recoverable engineering checkpoint, not a completed
acceptance certificate.
