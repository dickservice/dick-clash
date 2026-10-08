# Dick Service post-login functional closeout — 2026-10-08

## Scope and acceptance boundary

Continuation from fork `cb5bea7`, using `reports/functional-parity-20261008.md`, `docs/dick-service-port.md`, current pages, and reconstructed original `../aot-dick-full/asm/fl_clash/pages/dick_service_*.dart`. Edits are restricted to Dick Service pages, a new page test, and this report. No shared/API/core/config edits, server calls, commits, or external writes. Original behavior and independent defensive improvements are distinguished below; this is **not a verified 100% restoration**.

## Proven original discrepancies corrected

### Initial page load does not call `_reload` in the original

The previous report correctly identified awaited reloads but did not inspect the original initialization call sites. All four original `initState` methods directly assign their loader future:

- Mine `0x97adfc–0x97ae50`: `_load` call at `0x97ae20`, store at `0x97ae28`.
- Orders `0x985208–0x98525c`: `_loadOrders` call at `0x98522c`, store at `0x985234`.
- Shop `0x97ae5c–0x97aeb4`: `fetchPlans` call at `0x97ae84`, store at `0x97ae8c`.
- Tickets `0x98a450–0x98a4a4`: `_load` call at `0x98a474`, store at `0x98a47c`.

Fork initialization instead invoked an async `_reload`, creating a second error-bearing future discarded by `initState` even though FutureBuilder observed the loader. Restored direct assignment in all four pages. No initialization `setState` or discarded reload future remains.

### Ticket creation sheet scroll wrapper

Original `_CreateTicketSheetState::build` allocates `SingleChildScrollView` at `0x92134c`, stores its Column child at `0x921370`, and places it under Padding/SafeArea at `0x921398–0x9213b4`. Fork had only Padding/Column, leaving the submit control inaccessible or overflowing with the keyboard/small screens. Restored the scroll wrapper, retaining keyboard bottom padding and existing validation/busy guard.

### Post-login action error presentation

Original error closures stringify and `replaceFirst('Exception: ', '')`, rather than shared `compactError`:

- Gift redemption `0x90cc34–0x90cc44`.
- Mine reset subscription `0x88d0d0–0x88d0e0`; traffic reset `0x8b30f0`.
- Orders payment `0x90d4e4`, cancellation `0x90e870`.
- Purchase sheet `0x91f84c–0x91f85c`.
- Ticket submission catch references the original login error closure `0x88c32c` at `0x921634–0x921648` (the closure performs the same prefix removal).

Aligned these page-local presentations; no shared logging or transport mapping changed.

## Defensive functional fixes — not claimed as exact original parity

### Short/empty/error refresh physics

The exact original constructor argument descriptors establish that the original omits `physics`, not that it explicitly uses AlwaysScrollable:

- Mine successful list `0x88cbbc` and error list `0xab1bc8`: only `padding` optional.
- Orders empty list `0xab2e78` / error `0xab2ce8`: only `padding` optional; populated separated list `0x90d094` also only `padding` optional.
- Shop populated separated list `0x8b5ac4`: only `padding` optional; empty/error lists likewise omit physics.

Thus the earlier documentation's short-content refresh claim was stronger than its evidence. Keeping the already existing always-scrollable populated Shop/Orders/Tickets lists, added the same physics to the shared empty/error StateView and both Mine lists. This intentionally fixes a real short-content interaction gap rather than removing the fork's existing safety/usability improvement to mimic an original defect. Loading continues to use the original centered spinner, not invented refreshable loading content.

### UI reload error boundary

Original `_reload` really awaits the stored loader future (Orders `0x90d62c–0x90d6b0`; Mine `0x88d134–0x88d1b8`; Shop `0x8b6208`; Tickets `0x920220`). Kept that awaited, error-propagating transaction helper. Added a UI `_refresh` boundary that awaits `_reload` and consumes its duplicate error; the unchanged FutureBuilder still presents the loader failure. Toolbar, retry, pull-to-refresh, and successful redemption/ticket sheet return now use this boundary. Transaction flows keep `_reload` and their existing catches. Failed refresh therefore completes the indicator instead of producing a root-zone exception. This is a deliberate defensive fix, not an assertion that original callbacks suppress errors.

### Lifecycle guards

- `_reload` returns when unmounted.
- Mine checks mount again after payment route return, second reset confirmation, and reset-security completion before accessing Riverpod.
- Mine logout checks mount before provider reads after subscription URL lookup, then captures the provider-owned action before preference writes so the already-confirmed cleanup need not read a disposed ref between profile deletions.
- Orders checks mount after cancellation confirmation before `setState`.
- WebView progress callback ignores late notifications after disposal.

No transaction payload, endpoint, retry/polling, auth, expiry rule, navigation scheme, or safety guard was invented or removed.

## Regression coverage and verification

Added `test/pages/dick_service_post_login_test.dart`: **25 network-free widget regressions**, with caller-owned injected API clients on Mine/Orders/Shop/Tickets. Clients override fetch/submit methods; no network transport is invoked.

For each of four pages (24 tests):
1. Initial offline failure renders the error, one load, no uncaught exception.
2. Retry and toolbar failures stay in the error view without an uncaught duplicate error.
3. Pull-to-refresh works on short error and empty/success content.
4. Refresh future remains pending until the loader completes and resolves even on failure.
5. One-row/short successful content remains refreshable.
6. Loader failure after disposal is handled without a late initialization error.

One ticket-sheet test covers keyboard/small-height scrolling, submit reentrancy, and original error-prefix removal.

Executed:
- `/opt/flutter/bin/dart format lib/pages/dick_service test/pages/dick_service_post_login_test.dart`: pass.
- `/opt/flutter/bin/dart analyze lib/pages/dick_service test/pages/dick_service_post_login_test.dart`: **No issues found**.
- `git diff --check`: pass.

**Flutter tests were not executed in this subtask.** Both existing native asset hook `build_assets` values remain `true`; hook-enabled testing could build core and shared `pubspec.yaml` edits are outside the assigned write scope. Consequently the 25 tests are statically analyzed regression code, not 25 proven passing tests. Parent should execute them in an authorized hook-disabled test environment using:

```sh
cd /root/.openclaw/workspace/work/flclash-diff/fork
/opt/flutter/bin/flutter test --no-pub test/pages/dick_service_post_login_test.dart --reporter expanded
/opt/flutter/bin/flutter analyze --no-pub lib/pages/dick_service test/pages/dick_service_post_login_test.dart
```

Do not run the first command with the current hooks enabled if it would build core. Preserve/restore inspected pubspec bytes if the parent separately authorizes its existing temporary hook protocol. Full suite and fresh APK/device testing remain parent work.

During final inspection two additional untracked tests, `dick_service_flow_test.dart` and `dick_service_expiry_gate_test.dart`, appeared from concurrent work. This subtask did not write, run, or modify them; they are not counted in this report.

## Remaining acceptance gaps

- The new widget tests have not run; layout/gesture assertions need actual Flutter execution.
- API injection is caller-owned and assumes stable widget configuration, like the existing login test seam; replacing clients in-place is not a supported public lifecycle contract.
- Physical-device/live login, profile import and VPN/TUN, orders/cancellation/reset/redemption, WebView external URL and back behavior, and payment acceptance have not been exercised.
- Static AOT does not establish pagination, token refresh, payment callbacks/polling, offline grace, or undocumented server state transitions. None added.
- No fresh APK contains this increment. Original signing key, dirty original native-core source/provenance, and exact original build reproduction remain unavailable.
- Other possible original UI/async defects are not sufficient grounds for speculative changes; the adjacent-page audit made only the evidenced differences and explicit defensive fixes above.

## Files changed by this subtask

- `lib/pages/dick_service/_common.dart`
- `lib/pages/dick_service/gift_card.dart`
- `lib/pages/dick_service/mine.dart`
- `lib/pages/dick_service/orders.dart`
- `lib/pages/dick_service/payment_webview.dart`
- `lib/pages/dick_service/shop.dart`
- `lib/pages/dick_service/tickets.dart`
- `test/pages/dick_service_post_login_test.dart`
- `reports/functional-closeout-20261008.md`

## Parent execution follow-up

Parent ran the post-login tests alongside four expiry-gate tests: 10 passed, 19 failed (`../verification/autonomous-20261008/post-login-tests.log`). All six Shop tests passed. All Mine/Orders/Tickets tests failed before reaching their functional assertions: initial loads stayed pending (`pumpAndSettle timed out`) or disposal tests observed zero API calls. The ticket sheet test likewise timed out at initial mount, not at sheet layout.

The common cause is the Preferences future created by real-zone setup being awaited from Flutter fake-async tests. Fake-time pumping alone does not drain its real async continuations. Updated only the post-login harness with `tester.runAsync` plus a 30 ms real delay, following the parent's passing expiry harness. Applied it at mounting, retry/refresh/sheet settlement, pending-load call-count checks and submission checks. Settlement first pumps 400 ms to start refresh/route callbacks before flushing real-zone continuations. No production changes were justified by this log; Riverpod/globalState/layout exceptions were not present. Revised harness remains subject to parent retesting; no local Flutter execution or pubspec modifications occurred. Targeted static analysis passes.

Learning: shared completed futures established outside `testWidgets` can retain real-zone scheduling; use explicit real-async draining around consumers rather than interpreting an indeterminate spinner timeout as a production load failure.

### Second harness correction after parent retry

Parent retry (`post-login-tests-retry.log`) passed 18/25; six drag tests timed out, and ticket submission emitted an unhandled `ticket rejected` with no inline error. Refresh snapping starts on a subsequent frame, so one large pump before real-async draining was insufficient: revised settlement alternates eight 100 ms frame pumps with real-async draining, then asserts actual settlement. Drag starts 100 pixels below the list top rather than its center. The ticket completer previously originated in real-zone setup; moved its creation into the widget test error zone so rejected futures reach the sheet's catch. The sheet uses inline error text, not a global snackbar. No production changes or local Flutter execution. Parent retest pending.
