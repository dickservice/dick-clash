# Android dashboard core-status action parity — 2026-10-24

## Confirmed difference

The target APK's dashboard includes its core-status/restart action whenever editing is off. The fork previously used `if (!isEdit && coreLib == null)`, suppressing it on **all Android core states**, not only when connected: `lib/core/lib.dart:263` defines `coreLib` as `system.isAndroid ? CoreLib() : null`, and `CoreLib()` returns a singleton.

Target evidence is the full `../aot-dick-full/asm/fl_clash/views/dashboard/dashboard.dart`:

- `_buildActions` `0x8d96cc`, edit-only branch `0x8d9754`, status Consumer closure `0x8da4f4` construction/append `0x8d9758–0x8d97f4`. There is no native-library or connected-state visibility gate.
- Consumer watches `coreStatusProvider` `0x8da530–0x8da554`; connected comparison `0x8da584–0x8da590`. `objs.txt:53997–54016` resolves connected/connecting/disconnected independently of `coreLib`.
- Status UI includes connected check, connecting progress and disconnected restart. All route to `_handleConnection` `0x8dad20–0x8daf10`: fresh status read, return if connecting, confirmation dialog, then `CoreAction.restartCore()` at `0x8daf08`.
- Separate StartButton toggles running; it is not this confirmed core restart action.

Parent independently inspected the current source gate/getter and target Consumer branch after a read-only independent audit.

## Narrow change

`lib/views/dashboard/dashboard.dart` now includes `CoreStatusButton` solely when `!isEdit`, and removes its unused `core/core.dart` import. Existing `CoreStatusButton` confirmation, 600 ms connecting hold and error handling remain unchanged. No native lifecycle, security, VPN or generic start/stop behavior was altered.

## Regression coverage and validation

New `test/widgets/dashboard_core_status_test.dart` checks:

1. A source contract ensures the action gate is edit-only and never references `coreLib`. This is explicitly necessary because a Linux-host widget test cannot override `dart:io Platform.isAndroid`; ordinary host rendering alone would have missed the old Android gate.
2. Full DashboardView is mounted for all three CoreStatus enum values. The action exists outside editing, disappears after entering edit mode, and save controls remain.

Executed with `/opt/flutter/bin/flutter` (Flutter 3.47.1 / Dart 3.13.1), found live even though `flutter` is not on PATH:

- `flutter test --no-pub --reporter expanded test/widgets/dashboard_core_status_test.dart test/widgets/core_status_button_test.dart test/widgets/dashboard_layout_test.dart test/pages/dick_service_login_test.dart`: **18 passed**, 0 failed. This also validates the earlier login password keyboard assertion.
- `dart analyze lib/views/dashboard/dashboard.dart test/widgets/dashboard_core_status_test.dart`: **No issues found**.
- Targeted `git diff --check`: passed.
- Only the two existing native `build_assets` hooks were temporarily disabled for host Flutter tests; a Python finally restored `pubspec.yaml` byte-for-byte. Restored SHA-256: `165354b91b04f542bba741110530d2fe66e682cfcef92b81611ddd21ec1233e3`.

Logs outside the repo: `../verification/dashboard-core-status-20261024.log` and `../verification/dashboard-core-status-analyze-20261024.log`.

No fresh APK build, Android device test, commit or push. Tests establish source/widget coverage, not rendered or runtime Android equivalence. Preserve the rest of the dirty worktree.
