# Ticket priority default-zero: preflight blocked (2026-10-26)

**Disposition: implementation blocked before edits.** The requested safe Flutter baseline is not available under the permitted unchanged guard/hook arrangement. No production/test file was changed, no regression was added, and no Flutter command was executed. In particular, there is **no fresh failing assertion or passing test result** from this task. The explicit instruction to stop before source changes takes precedence over applying the obvious one-line correction without its required baseline.

Task: `restore-ticket-priority-default-zero`; run `f1abdbac-e4dc-4b6f-b827-36d81d482829`. Paths below are relative to `work/flclash-diff` unless stated otherwise.

## Direct static findings

- Target constructor: `aot-dick-full/asm/fl_clash/pages/dick_service_tickets.dart:1185–1203`, function `0x9c95d4`; **`0x9c95f8` stores integer zero into state field `0x1b`** (`stur xzr`). Current `fork/lib/pages/dick_service/tickets.dart:212–217` instead initializes `_level = 1` at line 215. Older notes claiming the correction had already landed are not evidence for the current dirty file.
- Dropdown: target `:214–260`, `0x920e78` loads that same integer field, `0x920ec4–0x920ed4` boxes it, and `0x920ee8` passes it to the dropdown constructor called at `0x920f04`. Current source `:283–293` uses `initialValue: _level`; therefore the live untouched source currently supplies **1**, not the target's **0**.
- Null selection: target `:1122–1133`, `0x92192c–0x92194c`, explicitly substitutes zero for null before storing `field_1b`. Current `:291–293` already preserves this with `value ?? 0`. Do not replace or remove that fallback.
- Submission: target `:898–921`, `0x921564–0x92159c`, awaits authentication, reloads state `field_1b` at `0x921580`, and forwards it as the third argument (`x3`) to `createTicket`. Target API `aot-dick-full/asm/fl_clash/common/dick_service_api.dart:10044–10108`, `0x9216e4`, saves this argument at `fp-0x20`, boxes it at `0x921774`, and stores it under literal `level` at `0x921764–0x921788`. The request path is `/api/v1/user/ticket/save` at `0x92180c` (`:10155–10160`). Current source `:241–245` similarly forwards `_level`; `fork/lib/common/dick_service_api.dart:239–248` includes it unchanged in request data. The API implementation is outside this writer's edit scope.
- Existing test seam: `fork/test/pages/dick_service_post_login_test.dart:99–111` records `submittedLevel` and returns the existing `ticketSubmission.future`; no new transport/client is needed. The null-fallback case `:1149–1186` already covers `2 → null → 0`, submitted zero, pending disablement, and re-enablement after failure. The validation/retry case `:1188–1224` never changes the dropdown, currently expects **1** at `:1209`, fails the completer at `:1210`, retries at `:1214`, and checks the second call count but not its level at `:1217`. Source catch/finally `:248–254` does not reset `_level`.

Smallest deferred change: add an untouched initial-dropdown/submission-zero regression using the existing fixture, capture its pre-fix failure, then change only `_level = 1` to `0`, correct the existing first-submit expectation to zero, and assert zero again after the retry. Keep the null-fallback test and behavior intact. **None of these edits was made.**

## Precise safe-run blocker

1. `command -v flutter` and `command -v dart` found no PATH entry, but the SDK is installed: `/opt/flutter/bin/flutter`, its cached tool snapshot, Dart VM, and Linux `flutter_tester` all exist. This is **not** an absent-SDK claim.
2. Current `fork/pubspec.yaml:8–13` has both `setup.build_assets: true` and `rust_api.build_assets: true`. `.agents/commands.md` documents that `flutter test` executes native build hooks. `fork/plugins/setup/hook/build.dart:4–6` invokes `CoreBuilder`, whose flag check is in `plugins/setup/setup_hooks/lib/src/core_builder.dart:17–19`; `fork/plugins/rust_api/hook/build.dart:8–15` skips only for an explicit false flag. `--no-pub` alone does not disable these hooks. This task forbids changing pubspec or hooks; no parent-owned disabled-hook validation window was supplied or present.
3. The unchanged `verification/restore-workers-direct-20261025/go-config/resource_guard.py:27–36` installs **KILL_PROCESS** rules for all `socket`, `socketpair`, `connect`, `bind`, `listen`, accept/send/recv calls, without a loopback exception. The installed Flutter host harness requires loopback/WebSocket IPC: `/opt/flutter/packages/flutter_tools/lib/src/test/flutter_platform.dart:42–47,285` and `flutter_tester_device.dart:274` (`HttpServer.bind`). Thus an offline widget test still cannot complete under this exact guard. This is a static incompatibility, **not a newly observed SIGSYS or failed test assertion**. A serialization lock cannot remove it.
4. Prior successful parent Flutter evidence is not a compliant reusable arrangement here: `reports/restoration-parent-review-20261025.md:30–43` records a temporary pubspec change and local sockets. Its exact `verification/restore-workers-direct-20261025/profile/parent-review/results.json` entry `focused-flutter-provider-neighbors` is `strace … /opt/flutter/bin/flutter test …` **without `resource_guard.py`**. Reusing that exception or inventing a different guard/wrapper is not authorized.

Consequently the named red/green Flutter runs, formatter, analysis, builds, APK/device execution, dependency resolution, and network work were not attempted. Resumption requires the parent to provide an already-authorized compliant test arrangement; this report requests no guard relaxation or hook/config workaround.

## Commands, integrity and dirty-scope care

Read-only commands included bounded `rg`/`sed`/`nl` on the anchors above; `command -v flutter || true`, `command -v dart || true`; SDK-file `ls`; `sha256sum`; and, after `git rev-parse --is-inside-work-tree` returned true in `fork`, scoped `git diff --check`, `git diff --numstat`, and git inventory/diff hashing. Scoped whitespace check exited **0** (pre-existing changes only); this is not a test pass. Initial project-root git probe found no repository; the actual worktree is `fork`.

`fork` HEAD: `a3785031015fffd4634eed39345f5bfa2d2a8190`. Both declared files were already dirty: source `102 additions / 28 deletions`, test `945 / 8`. No reset, checkout, cleanup, staging or commit was performed. Initial full porcelain inventory had **160 entries: 60 tracked-dirty, 100 untracked**; SHA-256 of `git status --porcelain=v1 -z --untracked-files=all` was `9e743b19825c21006a9350d52009e7ba932836acb066f38ff6cf003c1104cb44`.

SHA-256 before writing this report and on the pre-report recheck (identical):

| File | SHA-256 |
|---|---|
| `fork/lib/pages/dick_service/tickets.dart` | `a3bcee9cdc3cc59dabb8bc9185a273d31253b277bf4428808a0acc3b836a3fd6` |
| `fork/test/pages/dick_service_post_login_test.dart` | `22870f09b6ef03d71f23f66ad8e8db4c01b735cde50984e4c797574746fec543` |
| `fork/pubspec.yaml` | `165354b91b04f542bba741110530d2fe66e682cfcef92b81611ddd21ec1233e3` |
| `fork/pubspec.lock` | `faf1aaa5c62a5881e1e8a81d6bc888728499a1ab9e647e264a20ee758ef78104` |
| `fork/plugins/setup/hook/build.dart` | `cb2205094df8ee19ecfc124997027a7ee97566c2bd0633314e414d034329c25f` |
| `fork/plugins/rust_api/hook/build.dart` | `621788b874411206e040ddac5b486be06c88ce353ebafd86cab0ec440439dc77` |
| `verification/restore-workers-direct-20261025/go-config/resource_guard.py` | `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473` |
| Target tickets AOT text | `b4815c01d1d449b52fb7f97fc6b0c4ca4c99c84c7aad9227cf34d1faf0b26756` |
| Target API AOT text | `38c78e901aea3b4440eaf33ced8c89b56c56641640e700b405ca4d47035a6be0` |

Pre-report whole tracked binary-diff SHA-256: `afdb6eba20fdf43bef9f3141dc7c2a7d67c55304ffdeeec9713a1ba33833c222`; staged binary diff was empty (`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`). Final preservation check passed: **161 inventory entries, 160 excluding this report**, with the filtered inventory hash, whole tracked/staged diff hashes, and both scoped diff hashes identical to their pre-report values. Source/test, pubspec, lockfile, hooks, and guard content hashes above were also unchanged; scoped `git diff --check` again exited 0. This new project-local report is the only write from this task.

**Limitations:** this confirms a current-source versus static target-AOT discrepancy, not restoration. No fresh executable regression baseline/green result exists. Even successful future host tests would not establish original APK/device behavior, live API delivery, UI pixel parity, or whole-application parity.
