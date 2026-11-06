# Shop purchase-sheet restoration — 2026-10-25

## Status and scope

**Implementation and focused widget regressions are ready for parent-run Flutter tests.** This worker did not run `flutter test`, change hook flags, build an APK, or execute original APK/ELF/JS/device code. The owner retains the serialized Flutter validation lease and final review.

Only these fork source/report files were written:

- `lib/pages/dick_service/shop.dart`
- `test/pages/dick_service_purchase_test.dart` (one corrected summary-style expectation)
- `test/pages/dick_service_purchase_busy_test.dart` (new, six widget cases)
- `reports/restore-shop-purchase-20261025.md` (this report)

Evidence and worker-baseline artifacts are outside the fork at `../verification/restore-workers-direct-20261025/shop-purchase/`. Concurrent Mine/payment workers' files and all unrelated dirty work were left alone. No API/common/cache/model/provider/generated/dependency/config/coordination/scheduler changes, commit, push, reset, clean, or stash were made.

## 1. Independently verified original static provenance

The parent review at `../reports/shop-purchase-parent-review-20261024.md` was checked against the actual full AOT instructions and object table, not treated as an oracle by itself. Original paths below are relative to the work root (`..` from this fork).

Primary evidence:

- `aot-dick-full/asm/fl_clash/pages/dick_service_shop.dart`, SHA-256 `1f6b80136dd5efd9a649d3ddfbaccaa0ee1ccc51769ef998ddb64689a6cb31b1`
- `aot-dick-full/objs.txt`, SHA-256 `31b0aa796072c2351f5d19ea396da2ad6fe1c42e0610d564ba4db0ee33dc67de`

| Contract | Rechecked original evidence |
| --- | --- |
| Busy disables email/password/coupon | Build `0x91df94–0x91dfa4` loads busy and inverts it. Email stores that result into TextField `field_97` at `0x91e020`; password reuses it at `0x91e148–0x91e14c`. Coupon independently inverts busy at `0x91e274–0x91e280`, stores at `0x91e2fc`. Framework TextField AOT `0x792740–0x792768` reads this slot, falling back to decoration enabled only when null. |
| Busy spinner / idle cart | `0x91e554–0x91e568` chooses SizedBox@c09b91 versus Icon@c081d1. Object table lines 47408–47424 resolve box width/height 18 and CircularProgressIndicator stroke width 2. Lines 46271–46277 resolve the idle icon codepoint to 0xf0568 (`shopping_cart_checkout`). |
| Heading | `0x91dc00` loads TextTheme `field_1f`; `0x91dc08–0x91dc1c` applies FontWeight@bf2fc1. Object table lines 20917–20919 resolve 0x320 = 800. |
| Selection summary | `0x91dcd0` loads TextTheme `field_27`; `0x91dce4–0x91dd04` applies ColorScheme primary and the same w800. The generated Text is appended directly as the child at `0x91de98–0x91de9c`, not wrapped in an Align. |
| Guidance | `0x91df10` loads TextTheme `field_33`; `0x91df24–0x91df40` reads onSurfaceVariant with onSurface fallback. |
| Inline error | `0x91e424–0x91e44c` reads ColorScheme `field_6b` and creates TextStyle with that error color. |
| Menu / summary separators | Dropdown mapper `0x91faf0–0x91faf4` inserts exactly one space. Summary interpolation at `0x91dc80–0x91dc88` separately inserts ` · ` and must retain it. |
| Padding | `0x91dba4–0x91dbcc`: left/right 20, top zero, bottom viewInsets + 20. |
| Column / gaps | `0x91e674–0x91e67c` stores CrossAxisAlignment@c0f081; object table lines 52282–52287 resolve `stretch`. `0x91de8c–0x91dea8` uses boxes @c09a31 / @c09a71 after heading / summary; `0x91e510–0x91e518` uses @c09a51 before submit. Object table lines 47294–47304 resolves 8 / 16 / 20. Other input gaps remain 12. |

Theme-slot names were independently cross-checked against the full AOT TextTheme (15 fields) / ColorScheme (50 fields) layouts and ordered declarations in the installed Flutter source, not guessed from nearby text. ARM64 tagged loads are object offsets minus one:

- TextTheme: titleLarge object 0x20 → load 0x1f; titleSmall 0x28 → 0x27; bodySmall 0x34 → 0x33.
- ColorScheme: primary 0x0c → 0x0b; error 0x6c → 0x6b; onSurface 0x80 → 0x7f; onSurfaceVariant backing field 0xa4 → 0xa3.
- Installed `ColorScheme.onSurfaceVariant` getter already supplies the onSurface fallback.

The coupon sequencing matters: original login/await at `0x91f060–0x91f06c`, token persistence/await at `0x91f090–0x91f09c`, then coupon read/trim at `0x91f104–0x91f11c`, then createOrder at `0x91f144`. The fork reads coupon in the same later position; disabling input during busy closes the exposed UI editing window without rewriting that request flow. This is static original provenance, **not a claim of observed original-device execution**.

Exact bounded excerpts and mapping notes are saved in `static-provenance.md` in the verification directory.

## 2. Fork observations and implementation

Worker-start hashes exactly matched the parent's rehash:

- `shop.dart`: `99bec7e7042a312440f784ce32e35965dd2b436dfab9096cf0b7253fd67f3cac`
- Existing purchase test: `2eb9822f54f572f21beff358c2184a6a59898d6ba7096609d1d3ebdcd9524ddc`

The initial source omitted enabled on all three fields, always displayed the cart, used heading titleLarge without w800, summary titleLarge/w700 without primary, guidance outline without bodySmall, unstyled error, a middle dot inside menu labels, top padding 20, default column alignment, and 16/12/16 boundary gaps.

The purchase build now implements all verified values above (`shop.dart:400–515`). The redundant summary Align was removed so the summary, like the heading/button, actually takes the stretched column width. The selected-summary middle dot stays unchanged. Existing dropdown/submit busy disable behavior stays intact.

The old `dick_service_purchase_test.dart:141–147` oracle now asserts **titleSmall + primary + w800**. Its historical titleLarge assertion/test pass was not evidence of original parity and is not counted as such here.

A byte-for-byte baseline comparison confirms all 12,645 bytes before the purchase build remain unchanged (SHA-256 `a49679a683ded0647eec5d7720f270c3d40bdea250d7d5033270ed92c14e8b02`). This includes the invalid-period guard, `_submit`, auth/token persistence, createOrder/checkout arguments, payment/navigation calls, and order-history recovery, as well as shop/card code. No URL-safety or HTTP-body behavior was modified. See `preservation-checks.json`.

## 3. New executable regressions (written/analyzed; not worker-executed)

`test/pages/dick_service_purchase_busy_test.dart` uses a caller-owned fake API with separately completer-gated login and createOrder requests. Its Dio transport is replaced with a rejecting adapter; teardown checks there were zero transport calls. History/checkout are overridden to fail and are asserted unused. No test can intentionally reach payment/WebView construction.

Six widget cases cover:

1. First-purchase login **and** order pending states: all three TextFields disabled, their EditableText read-only/non-focusable, dropdowns/submit disabled, busy label and exactly 18×18/stroke-2 spinner instead of the cart. A coupon tap and fake IME edit during login cannot change its controller text; after login, the order receives the original trimmed coupon and persisted fake token. A duplicate submit does not issue another request. Order failure restores editability/cart and shows error-role text.
2. Login failure resets all controls/spinner, leaves no token/order request, and a retry clears the old error while pending; a second failure resets correctly again.
3. Saved authorization hides credential guidance/fields, skips login, locks the coupon during createOrder, then resets on failure without losing the saved fake token.
4–5. Distinct theme slots/colors and insets 0 / 88: full style equality for heading/summary/guidance, stretch/min column, exact 8/16/12…/20 gaps, padding 20/0/20/(inset+20), and full-width heading/summary/button.
6. Actual period-menu selection: menu labels use a single space; changed selection summary keeps the middle dot.

Pending-spinner assertions use bounded pump/async drains, not `pumpAndSettle` while requests remain incomplete. All mocked requests are explicitly failed/completed before the relevant test ends. Preferences completer and view metrics are restored by teardown.

## 4. Actually run local checks

Installed offline Dart SDK: **3.13.1 stable**. No dependency fetching/install was performed.

Passed:

```sh
/opt/flutter/bin/cache/dart-sdk/bin/dart format lib/pages/dick_service/shop.dart test/pages/dick_service_purchase_test.dart test/pages/dick_service_purchase_busy_test.dart
/opt/flutter/bin/cache/dart-sdk/bin/dart format --output=none --set-exit-if-changed lib/pages/dick_service/shop.dart test/pages/dick_service_purchase_test.dart test/pages/dick_service_purchase_busy_test.dart
/opt/flutter/bin/cache/dart-sdk/bin/dart analyze lib/pages/dick_service/shop.dart test/pages/dick_service_purchase_test.dart test/pages/dick_service_purchase_busy_test.dart
```

Final format check: 3 files, 0 changes. Final scoped analyzer: **No issues found**, exit 0. Logs: `format-final.log`, `format-check.log`, `analyze-final.log`.

One earlier analyzer iteration caught an invalid test-only `DropdownButtonFormField.items` getter assumption. It was corrected to inspect the rendered `DropdownButton` child, and final analysis was rerun successfully. The first log remains in `analyze.log`; there was no failed Flutter test hidden by this correction.

Worker-only baseline diff whitespace check and byte-preservation/hash checks are also saved in the verification directory. Initial `pubspec.yaml` hash was `165354b91b04f542bba741110530d2fe66e682cfcef92b81611ddd21ec1233e3`; it matched the observed post-edit hash. This worker never wrote that file or acquired the Flutter lease.

## 5. Parent test handoff and limits

From the fork, after the parent acquires its shared Flutter lease and manages/restores hook flags:

```sh
/opt/flutter/bin/flutter test --no-pub --reporter expanded --concurrency=1 test/pages/dick_service_purchase_test.dart test/pages/dick_service_purchase_busy_test.dart
```

**Status: NOT RUN by worker; ready for parent tests/review.** No hook flag mutation or unauthorized test execution was used to make a pass claim. A successful parent run is still needed to establish these widget regressions actually pass in the current shared checkout.

No original APK execution, Android/device/emulator run, screenshots/goldens, full-APK build, live login/network/order/payment transaction, WebView run, tunnel/listener/route/legacy activation, or 100% application parity was verified. This report closes only the assigned implementation and evidence-backed test authoring boundary, not final validation or full application restoration.

Artifacts: `initial-hashes.txt`, `initial-owned-git-status.txt`, `before/`, `static-provenance.md`, `preservation-checks.json`, `worker-only.diff`, `worker-diff-check.log`, `final-hashes.txt`, and local-check logs under `../verification/restore-workers-direct-20261025/shop-purchase/`.
