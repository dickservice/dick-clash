# Android APK/component contract audit — 2026-10-22

## Scope and artifact identity

This continuation compared the actual target, original comparator, and existing
candidate APK manifests, compiled resource tables, packaged assets, native
payloads, signing certificates, target smali, older source, and current fork.
No network, APK/device/emulator execution, dependency download, APK rebuild,
commit, push, reset, or worktree cleanup was performed. Existing dirty changes,
including VPN/JNI/Core work, were preserved.

The only production change in this continuation restores the evidence-backed
FilesProvider root summary `Data`. Host regression fixtures and documentation
were extended separately. This is not complete behavioral or binary parity.

Paths below are relative to `work/flclash-diff/` unless prefixed `fork/`.
Raw evidence is in `verification/android-manifest-20261022/` (`E` below).

| Artifact | Path | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| Target | `downloads/dick-service-1.0.15.apk` | 52,339,124 | `21ec9b04b9904e0a36452a4ed095ca3e3d2551a2993f5ea5208e1692d2cabfa1` |
| Original comparator | `downloads/FlClash-0.8.93-android-arm64-v8a.apk` | 51,822,763 | `f31181c9e40259936ac70d6bc3ad36a6755739229d3e784102cfaa59fa9dc647` |
| Existing candidate | `fork/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` | 54,368,053 | `76658e8d7e9bf3c9ead5a7f37a7695e04eccea3abc03ecc2510036b8c1ea363d` |

The candidate hash matches the historical 2026-10-15 graph-transport build in
`reports/js-graph-transport-20261015.md`; it is not a new October 22 build and
must not be presented as containing all later source changes or this patch.
`decoded-fl` is the original comparator, **not** the current candidate. An
earlier component audit confused these roles; its candidate/authority/scheme
conclusions were rechecked against the actual candidate, not carried forward.

`aapt dump xmltree`, `aapt dump badging`, `aapt dump resources`, and
`apkanalyzer manifest print` were used offline. The binary manifests saved by
apktool in both decoded directories match the respective APK ZIP entries.
Resource IDs were resolved to resource **names** for structural comparison;
matching resource names does not establish matching resource contents.

## Identity and top-level declarations

| Field | Target | Original comparator | Existing candidate |
| --- | --- | --- | --- |
| Package | `org.dickservice.client` | `com.follow.clash` | `org.dickservice.client` |
| Version name | `1.0.15` | `0.8.93` | `0.8.98` |
| Version code | `10015` | `2026054901` | `2026093401` |
| Minimum / target / compile SDK | 24 / 36 / 36 | 24 / 36 / 36 | 24 / 36 / 36 |
| Application label | `Dick Service` literal | `FlClash` literal | `@string/app_name`, badging resolves `Dick Service` |
| Application class | `com.follow.clash.Application` | same as target | `com.follow.clash.FlClashApplication` |
| Declared components | 25 | 25 | 25 |
| Requested permissions | 20 | 20 | 21 |

Version, signing and build metadata are not network/runtime behavior fixes.
No version or signing change was made. Current source pubspec remains
`0.8.98+2026091401`; ABI-adjusted APK version codes are artifact evidence, not
a reason to overwrite source versioning.

Target-only requested permissions relative to the candidate:

- `android.permission.RECEIVE_BOOT_COMPLETED`
- `android.permission.POST_PROMOTED_NOTIFICATIONS`

Candidate-only requested permissions:

- `android.permission.ACCESS_COARSE_LOCATION`
- `android.permission.ACCESS_BACKGROUND_LOCATION`
- `com.android.permission.GET_INSTALLED_APPS`

The other 18 requested permissions and both signature-protected custom
permission declarations match. Target and candidate query visibility both
contain `GET_CONTENT` with MIME type `*/*`. Camera, touchscreen and leanback
features remain optional in both; the candidate adds optional Wi-Fi.

The extra location declarations originate in the current `wifi_ssid` plugin;
its Android implementation uses background-location checks. The OEM package
permission is used by current `PackageResolver`/`AppPlugin`. Removing those
permissions to imitate the old manifest would affect current features. Neither
merged APK manifest registers a `BOOT_COMPLETED` action, and the inspected
first-party target smali has no such action reference. Permission presence
alone does not prove a boot handler or justify adding one. Promoted-notification
usage is likewise not established by its declaration. These permissions were
not changed.

After excluding manifest identity metadata, substituting package-derived
permissions/actions/authorities and branding, and removing the added
`dickservice` scheme, the target and original comparator have identical
normalized declaration shape. This says nothing about bytecode or resource
value equivalence. See `E/target-vs-original-inventory.json` and
`E/packaging-review.json`.

## Components, intents and access boundaries

### Already aligned declarations

- `MainActivity` has the same normalized manifest declaration in target and
  candidate: exported, `singleTop`, resize/configuration flags, launcher and
  leanback categories, Quick Settings preferences, Flutter normal theme, and
  `VIEW`/default/browsable import for `install-config` with `clash`, `clashmeta`,
  `flclash`, and `dickservice`. No missing Dick scheme was found.
- `TempActivity` versus `QuickActionActivity`: same exported/exclude-from-recents
  declaration, transparent-theme resource name, and exact public
  `org.dickservice.client.action.START`, `.STOP`, `.TOGGLE` action filters.
  APK smali and current source dispatch the three actions asynchronously and
  immediately finish. The fork additionally reports toggle shortcut use and
  uses the centralized state owner. No missing action ID was found.
- `TileService` retains its exported declaration, `BIND_QUICK_SETTINGS_TILE`,
  tile action and toggleable metadata. Its label changes from a literal to the
  matching app-name resource. Both implementations use PendingIntent at API
  34+ and the Intent overload below. Current transitional tile states and
  coroutine ownership must not be inferred equivalent from those entry paths.
- `VpnService` remains non-exported, protected by `BIND_VPN_SERVICE`, with the
  VPN intent and `specialUse`/`vpn` subtype. The process boundary differs below.
- FilesProvider authority, export, URI-grant and `MANAGE_DOCUMENTS` declarations
  match: `org.dickservice.client.files`. There is no authority restoration to do.
- All five provider authorities match, including image picker, Firebase,
  ML Kit, and AndroidX startup authorities.

### Architecture differences, not action renames

| Target | Current candidate/source | Classification |
| --- | --- | --- |
| `Application` | `FlClashApplication` | Application class migration; inspected attach path initializes global state in both, not exhaustive parity |
| `TempActivity` | `QuickActionActivity` | Entry component rename; public action IDs retained |
| `BroadcastReceiver` receives `SERVICE_CREATED` / `SERVICE_DESTROYED` | `ServiceBroadcastReceiver` receives `VPN_START_REQUESTED` / `VPN_REVOKED` | Different event meaning, not interchangeable names |
| `CommonService` | `ProxyService` | Foreground proxy-role migration; no complete lifecycle equivalence established |
| `RemoteService` AIDL stub | No RemoteService; `ServiceController` uses local binders | IPC/process architecture migration |
| VPN/Common/RemoteService/FilesProvider in `:remote` | VPN/Proxy/FilesProvider in main/default process | Different crash/lifetime/IPC boundary; `:remote` is not an `isolatedProcess` declaration |
| No SessionLifecycleService declaration | Disabled, non-exported `com.google.firebase.sessions.SessionLifecycleService` | Dependency/merged-manifest difference, not proof of active telemetry |

Target services emit generic created/destroyed events from lifecycle callbacks;
the old receiver routes those to start/stop handling. Current VPN start/revoke
broadcasts originate from explicit system callbacks and converge through
`ServiceState`/`ServiceStateMachine`; the receiver uses `goAsync` with a one-shot
broadcast lease. Mapping generic lifecycle events to user intent or restoring
the old remote process wholesale would violate current ownership/safety
contracts. No broadcast, service or process declaration was changed.

Target and candidate each have six explicitly exported components. The roles
are MainActivity, quick-action activity, app broadcast receiver, TileService,
FilesProvider, and AndroidX ProfileInstallReceiver. The app receiver,
TileService, FilesProvider, and ProfileInstallReceiver retain signature, tile,
documents, and DUMP permission protection respectively. All
other declared components are explicitly non-exported. The full 25-component
lists, attributes, intent filters, metadata, authorities and libraries are in
`E/{target,candidate,original}-inventory.json`; only three common component
records differ after resource-name normalization (FilesProvider/VpnService
process and TileService label representation). All application-level metadata
and uses-library records match after that normalization.

Source anchors:

- `fork/android/app/src/main/AndroidManifest.xml:31-119`
- `fork/android/service/src/main/AndroidManifest.xml:7-38`
- `fork/android/common/src/main/AndroidManifest.xml:4-8`
- `fork/android/app/src/main/kotlin/com/follow/clash/QuickActionActivity.kt:11-22`
- `fork/android/app/src/main/kotlin/com/follow/clash/ServiceBroadcastReceiver.kt:14-51`
- `fork/android/service/src/main/java/com/follow/clash/service/ManagedService.kt:14-21`
- `fork/android/app/src/main/kotlin/com/follow/clash/ServiceController.kt:166-228`
- `source/android/service/src/main/java/com/follow/clash/service/RemoteService.kt:25-99`
- `decoded-dick/smali/com/follow/clash/BroadcastReceiver.smali:21-116`
- `decoded-dick/smali/com/follow/clash/TempActivity.smali:76-241`

## Applied minimum restoration: FilesProvider root summary

Direct evidence:

- `decoded-dick/smali/com/follow/clash/service/FilesProvider.smali:603-615`
  sets the root `summary` to `Data`.
- `source/android/service/src/main/java/com/follow/clash/service/FilesProvider.kt:45`
  contains the same value.
- The fork's `queryRoots` already exposed the summary column but left it unset.

Restored one production line at
`fork/android/service/src/main/java/com/follow/clash/service/FilesProvider.kt:27`:

```kotlin
.add(DocumentsContract.Root.COLUMN_SUMMARY, "Data")
```

This only restores root presentation metadata. Root ID `0`, root document ID
`/`, app-title lookup, authority, paths and permissions are unchanged.

Important retained differences:

- Both advertise `/` as root document ID and map root children to `filesDir`.
  The fork also maps `queryDocument("/")` to canonical app storage; the target's
  direct `File(documentId)` behavior is not copied.
- The target directly constructs files from supplied document IDs. The fork
  canonicalizes and rejects paths outside `filesDir`, including the inspected
  sibling-prefix/traversal/symlink cases. This safety improvement is retained.
  These checks are not proof against concurrent symlink/TOCTOU races.
- Target document flags are `6` (`SUPPORTS_WRITE | SUPPORTS_DELETE`) for every
  row. The inspected target/source class has no `deleteDocument` override.
  The fork advertises write only for files and no directory-write/delete
  support. Do not re-add a capability flag without an implemented, approved
  Documents UI operation contract.

The existing standalone JVM fixture now compiles the actual FilesProvider
alongside the actual VpnService. Eleven added provider cases cover root metadata,
custom projection, root resolution, child enumeration, conservative directory
flags, in-root canonical paths, outside/sibling/traversal/symlink rejection and
missing context. Android context/cursor/resource/open APIs are boundary doubles;
filesystem canonicalization uses temporary host storage. The open double records
file/mode without opening an Android fd. This does not test installed authority,
URI grants, permissions, Documents UI, or Android framework behavior.

## Assets, native payloads, Firebase and signing

`dick_rule.js` is identical in target, candidate and current source:
55,840 bytes, SHA-256
`d2b761ac9b854c16fe4df2108e1c34c3fd889d7a55c867a306227de8aa0df55c`.
The original comparator lacks this asset. This is asset identity, not JS runtime
or rule-execution equivalence.

Target and candidate each contain 15 arm64 native libraries. Six are byte-equal
(barcode engine, four Crashlytics libraries, datastore counter), eight common
library paths differ in bytes, and one runtime library is replaced:
`libfastdev_quickjs_runtime.so` in target/original versus `librust_api.so` in the
candidate. The latter matches current `plugins/rust_api` and Rust `rquickjs`
source; `script/mod.rs:27-33` creates a per-evaluation runtime/context. This
explains the packaging architecture, not host timer/XHR/fetch equivalence. Keep
that residual in `fork/reports/js-persistent-runtime-design-20261022.md` open.

Compiled resource-table review, **not ZIP entry-name inspection**, finds:

| String resource | Target | Candidate | Original comparator |
| --- | --- | --- | --- |
| `google_app_id`, `google_api_key`, `gcm_defaultSenderId`, `project_id` | absent | present | present |
| `google_storage_bucket` | absent | absent | present |
| `com.google.firebase.crashlytics.mapping_file_id` | absent | present | absent |
| `com.crashlytics.android.build_id` | absent | absent | present |

All retain Firebase init/component declarations, property metadata and native
Crashlytics payloads. The raw resource/signing side audit's empty
`firebase_resource_entries` means no matching ZIP filenames; it is **not**
evidence that compiled resources are absent. `E/packaging-review.json` contains
the resource-table cross-check and independent verification of all 45 native
library hashes. No telemetry-enabled/disabled, initialization or egress claim
is established. Dependencies, resource generation and Firebase policy were not
changed.

All three APKs pass `apksigner verify`; v2 is true, and v1/v3/v3.1/v4 are false.
Certificate SHA-256 values:

- Target: `8b65aee39fd8bd5b0f6f11a7b4d71414d28e3948be94c7043f5702b0511304ea`
- Candidate: `0bd4400e58f492f3b86975fa1421cb1645bc915fd70c42f4b648665400a3e992`
- Original: `2859e236b6c1c6073773752678c52e8e902a9503ae9beed6729ca999c376841c`

Target and candidate have the same certificate DN but different certificates
and public keys. Valid candidate signing does not establish original-key or
ordinary same-package update compatibility. An authorized original key or a
separately verified accepted signing relationship would be needed for that
claim. No signing material was created, changed or copied.

## Fresh offline verification

- Actual manifest/source contract assertions: **18 passed**. Evidence:
  `E/manifest-contract-checks.json`.
- Standalone host project with `test --rerun-tasks`: **18 passed**, zero
  skipped/failures/errors (**11 provider + 7 VPN lifecycle**). Both production
  Kotlin classes compiled. Evidence: `E/service-host-after-fix.{log,json}`.
- Actual Android `:service:compileDebugKotlin`: executed and passed. Combined
  `:common:testDebugUnitTest` / `:service:testDebugUnitTest` command passed;
  common task was UP-TO-DATE (30 cached cases), service task executed (23 cases,
  no failures). Do not count the cached common cases as newly executed tests.
  Evidence: `E/android-module-compile-tests.{log,json}` and
  `E/android-module-test-counts.json`.
- JNI TUN/callback-retention/string-failure fixtures: passed for arm64-v8a and
  x86_64 headers. Evidence: `E/jni-arm64.log`, `E/jni-x86-64.log`.
- Protection-status JNI/C/Go bridge fixtures: passed. Evidence:
  `E/protect-status.log`.
- `git diff --check`: passed; scoped/new-file whitespace checks and the scoped
  comment-density gate passed.
- Before this continuation's edits, all **2,090** baseline regular source files
  matched the previous snapshot. Final source comparison is recorded in
  `E/source-delta.json`; only the scoped provider/test/docs/learning additions
  are permitted. All three APK hashes remain unchanged.

Flutter full suite/analyze, complete Go/Rust suites, app-module tests, full APK
build and device smoke were not rerun in this continuation. Earlier results are
historical, not acceptance of this provider patch. Native host fixtures and
Kotlin compilation do not prove real Android VPN/PFD/JNI behavior.

## Minimum remaining closure work

1. In an authorized next build, freeze the full dirty outer/nested source set,
   rebuild/package and re-inspect the output. Existing APKs do not contain this
   root-summary change or all later source work. Keep artifact provenance
   separate from source test evidence.
2. Verify Documents UI rendering/root navigation, granted URI access and any
   intended write/delete capability on Android. Preserve containment. Do not
   turn unsupported flags into deletion APIs for literal parity.
3. Keep service/process migration explicit. Quick Settings, Always-on VPN,
   revoke and fd/callback cleanup need controlled platform acceptance; generic
   service-created/destroyed notifications must not become new intent owners.
4. Resolve Firebase policy/configuration only with an explicit product decision
   and suitable code/config/runtime evidence, not resource stripping guesses.
5. Keep signing/version decisions separate from behavior; do not assert target
   update compatibility from the displayed certificate DN.
6. JavaScript persistent-host lifecycle, parsed/effective Go fingerprint/TUN/
   sniffer behavior, legacy transport activation and full AOT scenario parity
   remain the existing bounded follow-ups. No further production Go/native or
   lifecycle patch was justified by this inventory.
