# Android binding verification after the v0.9.5 integration

The Android core now uses `gomobile bind`, implemented by `android/core/build.gradle.kts`, rather than the previous handwritten `android/core/src/main/cpp` bridge. The generated AAR and Kotlin consumers must be checked through the Android Gradle build.

## Historical checks (not applicable to the current bridge)

These retained tools/fixtures describe the removed handwritten bridge, not the current production binding:

- `tool/check_android_jni_syntax.sh` and `tool/check_android_jni_link.sh`, and their checker self-tests.
- `tool/test_android_tun_jni.sh` and `android/tests/native/`.
- `android/tests/event-retirement/`: historical event-listener retirement model; its extraction/host runner is not proof of the new service implementation.

They are retained as regression-design references. Missing handwritten C++ sources are expected; do not restore obsolete bridge code to make these checks green, and do not report checker self-tests as production JNI coverage. Their lifecycle, exception, string-ownership and callback-retirement assertions require an explicit port before they apply to the generated binding.

## Current checks

Use the pinned Android toolchain and the repository's Gradle tasks. In particular, `:core:compileDebugKotlin`, `:service:compileDebugKotlin` and `:app:compileDebugKotlin` exercise gomobile generation and its Kotlin consumers. Run the corresponding module unit-test tasks too. A run excluding Flutter compilation/assets verifies Android integration only: it is not a complete APK build.

A complete APK additionally requires Flutter compilation, generated Dart models, native asset hooks and packaging to succeed. Neither compilation nor JVM tests prove device VPN permission handling, TUN traffic, production login, or real download-speed measurements. Those need separately authorized device/end-to-end verification.
