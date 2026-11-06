# Payment WebView presentation/opener restoration — 2026-10-25

## Outcome and validation boundary

Implemented the already-evidenced presentation and opener deltas in `lib/pages/dick_service/payment_webview.dart`, and authored `test/pages/dick_service_payment_presentation_test.dart` using an entirely offline WebView platform fake. This is an implementation, not another static-only proposal.

**Executed:** scoped direct-SDK `dart format`, no-change format verification, scoped `dart analyze` (**No issues found**), and byte/hash-based preservation checks. **Not executed:** any `flutter test`, including the new tests, the read-only payment-back suite, and the prepared starting-source red comparison. No explicit parent serial Flutter lease was received; the worker did not change parent-owned hook flags. Authored tests below must not be reported as passing until the parent executes them.

No network access, package installation/resolution, native WebView, device, checkout, payment, full APK build, target JS/APK/ELF execution, commit, reset, or clean was performed. No APK/runtime/signing or full visual-parity claim is made.

## Scope and starting state

Production edits are restricted to the payment page. The only other candidate files added are this report and the new payment-presentation test. Scratch artifacts are under:

`verification/restore-workers-direct-20261025/payment-presentation/` (relative to the work root).

The starting page SHA-256 matched the parent's independently supplied value:

`ff25e82fea32a8f69a9452a12f2684cb16a9f6f41dbf99a4dce964a76a72803d`.

The page already had uncommitted live-history/CommonPopScope work. Its complete starting bytes and pre-existing git delta were saved as `payment_webview.dart.before` and `payment-source-preexisting.diff`. The new production patch is calculated against those starting bytes, **not** git HEAD. The public page/opener `String? tradeNo` API, all initialization/delegate/history methods, and the pre-existing pop hook remain intact.

## Local original evidence → implementation

Directly inspected `aot-dick-full/asm/fl_clash/pages/dick_service_payment_webview.dart`, the referenced `objs.txt` entries, local scaffold/color-scheme evidence, and the independent `reports/payment-presentation-parent-review-20261024.md`. Bounded excerpts are preserved in scratch `evidence-excerpts.txt`.

| Original evidence | Implemented behavior |
| --- | --- |
| Build `0x90ec74–0x90ec9c`; `IconData@bec2c1`, `objs.txt:2740–2744`, codepoint `0xf2ef`; local Material icon constant resolves to `receipt_long_outlined` | Header receipt icon, size 18, foreground `onSurfaceVariant` |
| `0x90edc8–0x90edd0`; `SizedBox@c09b51`, `objs.txt:47400–47402`, width 8 | Receipt/text gap 8 |
| `0x90eca0–0x90ecd8` constructs prefix/order interpolation with no null/nonempty presentation branch | Always renders `'订单号：${widget.tradeNo}'` inside `Expanded` |
| TextTheme `field_33` at `0x90ecf4`; `copyWith` and ColorScheme `field_a3` / fallback `field_7f`, `0x90ed10–0x90ed44` | `bodySmall?.copyWith(color: onSurfaceVariant)` |
| `TextOverflow@c0f301`, `objs.txt:52422–52426`; `0x90ed68–0x90ed78`, tagged integer 2 | `TextOverflow.ellipsis`, `maxLines: 1` (not two lines) |
| `0x90ef30–0x90ef4c`, `EdgeInsets@beef61`, `objs.txt:5117–5122` | Header `Padding(horizontal: 16, vertical: 8)` |
| `0x90ef50–0x90ef9c`, ColorScheme `field_9f` / surface fallback | Header `Material(color: surfaceContainerHighest)`, normal elevation 0 |
| ColorScheme factory `surfaceContainerHighest` at `0x508e40` → `field_9f` at `0x509a90`; `onSurfaceVariant` at `0x509018` → `field_a3` at `0x509a9c` | Uses exact semantic roles rather than nearby `surfaceContainerHigh`, `surface`, or `onSurface` substitutions |
| Target CommonScaffold `0x90f1cc–0x90f1f8`; `_buildActions` `0x8ca948–0x8ca95c`; `genActions` `0x8b7fa4` (default 4 at `0x8b8000`, trailing width-8 object at `0x8b80c8`) | Existing `CommonScaffold` and existing `genActions` API; refresh then close, separator 4, trailing gap 8 |
| Opener `0x8b31e0–0x8b31f8` returns for unmounted context before Navigator lookup | `if (!context.mounted) return;` precedes `Navigator.of(context).push(...)` |

The installed `material_ui-1.0.1` ColorScheme getters explicitly implement `surfaceContainerHighest => _surfaceContainerHighest ?? surface` and `onSurfaceVariant => _onSurfaceVariant ?? onSurface`. Using these existing getters preserves the recovered fallback semantics without a new abstraction or dependency.

### Scaffold integration choice

Examined the actual reusable implementation before editing. `CommonScaffold` already accepts a custom `AppBar`; `lib/pages/editor.dart:179–204` uses the same `CommonScaffold(appBar: AppBar(actions: genActions(...)))` pattern. This page now follows that supported path, keeping `animateColor: true` and `centerTitle: false`, the reusable scaffold's normal defaults.

This narrow integration avoids global changes. It also avoids `CommonScaffold._buildTitle` eagerly requiring app-specific localization in the existing read-only payment-back test's minimal `MaterialApp` harness. The page's title remains the already-evidenced literal `订单支付`; no new strings were introduced. The custom AppBar supplies the same default automatic back affordance under an ordinary payment route, while the outer existing CommonPopScope continues to own live WebView-history interception. Inherited edit/search/back-action customizations of other pages were not changed or exercised.

### Nullable/empty order limitation

The safer nullable public API remains `String?`. Its presentation is deliberately plain Dart interpolation, matching the inspected target construction:

- `'AB123'` → `订单号：AB123`
- `''` → `订单号：`
- `null` → `订单号：null`

The literal `null` suffix is intentional for this boundary test, not a desirable checkout value, a new domain-validation rule, or evidence that the target's ordinary order flows produce null. Current callers pass their actual order trade number. No call sites/model/API were changed and no speculative placeholder was introduced.

## Preserved behavior

Scratch `preservation-checks.json` records eight passing **static** checks, including:

- The page/opener public API and the entire production region containing `initState`, navigation delegate, HTML-before-URL selection, `_updateCanGoBack`, `_onPop`, and `_goBack` are byte-identical to the starting page.
- The outer CommonPopScope and its pre-existing live-history hook are retained unchanged. Cached `_canGoBack` still only controls toolbar presentation.
- Refresh still calls `_controller.reload`; close still directly pops the route without walking WebView history. Action labels, icons, and business order are unchanged.
- Header remains before optional progress and expanded WebView; the two progress/WebView expressions are unchanged. Progress/mounted callbacks are unchanged.
- HTTP/HTTPS handling, malformed-URI prevention, and non-HTTP delegation to the existing `dialogs.openUrl` confirmation/launcher path are unchanged. No fake external-launch bypass, automatic launch, or speculative non-Android opener branch was added.
- All six hashed read-only neighboring files, including the existing payment-back test, match their starting hashes.

The external-dialog/launcher path is **statically preserved**, not newly executed. This task does not claim payment completion or real platform URL-launch behavior.

## Offline regressions authored (14 generated widget cases, not executed)

The new test uses the installed transitive `webview_flutter_platform_interface` exactly as the existing back-test pattern does: a fake controller/delegate/widget records actions and builds only a keyed SizedBox. Fixture URLs use the reserved `.invalid` domain; the fake `loadRequest` records a URI and does no network/native work.

Cases assert:

1. Exact receipt icon, icon size/color, 8-unit icon/text gap, `Expanded` text, `bodySmall` copy/color, one line, ellipsis, header Material/color/elevation, and 16/8 padding/widget geometry under both light and dark explicit-role themes (2 cases).
2. Unset variant roles fall back to `onSurface` / `surface` (1 case).
3. Nonempty, empty, and null order-number interpolation and persistent receipt/header text (3 cases).
4. A 200-character order actually overflows an ellipsizing one-line RenderParagraph on a 320-wide fake viewport while cached-history toolbar back is visible (1 case).
5. Reusable scaffold/AppBar composition, refresh/close order/icons/tooltips, generated separator 4 and trailing gap 8, including action-boundary geometry rather than tooltip-inner geometry (1 case).
6. Fake HTML initialization, unrestricted JS setting, refresh, and unconditional close bypassing WebView history (1 case).
7. Header/progress/WebView body order, progress values/removal, and callbacks after page disposal (1 case).
8. One integration guard that changing the scaffold has not bypassed existing live-history pop interception (1 case). The completed history implementation was not rewritten.
9. HTTP/HTTPS navigation and malformed URI guard (1 case).
10. A captured, actually disposed BuildContext produces no Navigator push or WebView construction (1 case).
11. A mounted opener pushes a MaterialPageRoute and its returned Future completes only after close (1 case).

The existing `test/pages/dick_service_payment_back_test.dart` was read only; its SHA-256 remains:

`e0080ee094b0b64cdc1235c015e2bc4f4d384ed7ce25d1bd6c186bf8c4ac1832`.

## Executed verification

Working directory: `fork`.

```sh
/opt/flutter/bin/cache/dart-sdk/bin/dart format \
  lib/pages/dick_service/payment_webview.dart \
  test/pages/dick_service_payment_presentation_test.dart

/opt/flutter/bin/cache/dart-sdk/bin/dart format --output=none --set-exit-if-changed \
  lib/pages/dick_service/payment_webview.dart \
  test/pages/dick_service_payment_presentation_test.dart

/opt/flutter/bin/cache/dart-sdk/bin/dart analyze \
  lib/pages/dick_service/payment_webview.dart \
  test/pages/dick_service_payment_presentation_test.dart
```

- Format: exit 0; final no-change check reports `Formatted 2 files (0 changed)`.
- Analyze: exit 0, `No issues found!` using the installed direct Dart SDK (3.13.1).
- Scoped whitespace check: no errors.
- Eight custom static preservation checks: passed; details and read-only hash pairs in `preservation-checks.json`.
- Logs/exit files: `format.log`, `format.exit`, `format-check.log`, `format-check.exit`, `analyze.log`, `analyze.exit`.

These commands do not constitute widget runtime validation.

## Parent-owned Flutter verification still required

Run only after the parent explicitly confirms both setup/rust hooks are off and no competing Flutter run exists. The worker did not edit hook flags or launch Flutter. Recommended focused command from `fork`:

```sh
/opt/flutter/bin/flutter test --no-pub --concurrency=1 --reporter expanded \
  test/pages/dick_service_payment_presentation_test.dart \
  test/pages/dick_service_payment_back_test.dart
```

A safe starting-source comparison is prepared entirely in the permitted scratch directory, without resetting/replacing the shared production page:

- `payment_webview_baseline.dart`: exact preserved starting page except its `_common.dart` import is rewritten to the equivalent package URI, because the scratch file is outside the original directory.
- `baseline_payment_presentation_test.dart`: exactly the authored test except its payment-page import points to that starting-source scratch file using a file URI.
- `overlay-identity.json` and `preservation-checks.json` document/verify those sole transformations.

Parent may run the baseline under the same exclusive test lease, from `fork`:

```sh
/opt/flutter/bin/flutter test --no-pub --concurrency=1 --reporter expanded \
  /root/.openclaw/workspace/work/flclash-diff/verification/restore-workers-direct-20261025/payment-presentation/baseline_payment_presentation_test.dart
```

Expected baseline failures are the missing header/layout/scaffold assertions and unmounted-context opener regression; **this is a prediction, not an observed red run**. Do not treat compile/harness failures as a valid behavioral red signal. The baseline overlay and its launcher command have not been runtime-validated. Parent should record actual exit status/results separately before claiming red/green.

## Final hashes and artifacts

- Payment page after this worker: `ce6b7858a4d10359d0c8b5b465057231af7bbca5e3e4625da07aaa84fb981321`.
- New presentation test: `3ff85d7fa92f1a18bb09ddda61cd0cf21f5aee584da832a837618f9e71e96d17`.
- `before-sha256.json` / `after-sha256.json`: baseline/final hashes, including preserved read-only neighbors.
- `worker-production-only.patch`: production-only delta against the preserved starting page.
- `worker-only.patch`: production delta plus new test/report, excluding the pre-existing dirty delta and all other workers' changes.
- `artifact-sha256.json`: content hashes for the report, patches, test, overlays, evidence and validation artifacts; stored separately so the report need not recursively hash itself.
- `payment-source-preexisting.diff`: pre-existing dirty delta retained for provenance, not part of this worker's patch.

Remaining uncertainty: Flutter regressions still require parent execution; device layout, native WebView, platform external-URI behavior, actual checkout/payment results, and complete rendered APK parity remain unverified.
