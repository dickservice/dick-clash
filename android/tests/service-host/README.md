# Production Android service/provider host regressions

Run from `fork/` using a locally installed Gradle 9.2.1:

```sh
gradle --offline --no-daemon -p android/tests/service-host test --tests host.VpnServiceLifecycleTest
gradle --offline --no-daemon -p android/tests/service-host test --tests host.FilesProviderContractTest
```

This standalone JVM fixture compiles **the actual** `android/service/src/main/java/com/follow/clash/service/VpnService.kt` and `models/VpnOptions.kt` directly. It does not copy the lifecycle state machine or change the application/module build. Kotlin 2.2.20 and JUnit 4.13.2 are cached locally; the buildscript annotation pin uses locally cached 2.38.0 instead of an unavailable offline artifact resolution for 2.27.0. No downloads are needed in the verified local environment.

Android framework, Core, ServiceModules and fd ownership are boundary doubles. A latch in the host ParcelFileDescriptor detach operation pauses after detachment and before the production service can enter native start. The terminal operation runs to completion before releasing that latch. Tests assert stale rejection, no native entry, exactly-once owned-fd closure, module cleanup, terminal-instance rejection, and preservation of a newer start when the obsolete start fails. Replacement cases start a previous TUN first. Native failure and denied establish also exercise the actual service catch path.

This is stronger than a copied/pure ServiceState mock, but is **not** an Android-created service, real TUN/PFD, platform revoke, JNI/Go listener, callback global-reference accounting or packet-routing test. Fake modules only track lifecycle calls; they do not prove asynchronous production module callbacks drained. Those acceptance rows remain open. The fixture has no system permission grant/bypass, device invocation, network operation or app initialization.

The same project compiles the actual `FilesProvider.kt`. Its contract suite pins root ID `0`, root document ID `/`, app-title lookup, the APK's `Data` summary, custom projections, and root-to-`filesDir` mapping. It also checks canonical in-root access, rejection of outside paths, sibling-prefix paths, traversal, symlink escapes and missing context, plus the fork's conservative directory/write flags. The filesystem is real temporary host storage; cursor/context/resource and document-open APIs are boundary doubles. The open double records the resolved file and mode without opening an Android descriptor. This does not prove installed provider authority, URI grants, Android permission enforcement, Documents UI rendering, or resistance to concurrent filesystem races.
