# Alkemio Messenger — Native Android Client

Native Jetpack Compose Android client (`io.alkem.messenger`) over the shared Rust `alkemio-core` / `alkemio-ffi` UniFFI engine and Alkemio Clarity design system.

## Prerequisites

- JDK 17 (`JAVA_HOME`)
- Android SDK (`ANDROID_HOME`) with `platforms;android-35`, `build-tools;35.0.0`, and NDK `27.2.12479018` (`ANDROID_NDK_HOME`)
- Rust toolchain with targets `aarch64-linux-android` & `x86_64-linux-android` and `cargo-ndk`

## Build & Test

1. Build native Rust `libalkemio_ffi.so` (`arm64-v8a`, `x86_64`), generate UniFFI Kotlin bindings, and sync Clarity Kotlin tokens & Lucide vector drawables:

```bash
./scripts/build-android-ffi.sh
```

(Pass `--release` for release `.so` builds or `--bindings-only` to refresh Kotlin bindings/tokens/icons without re-running `cargo-ndk`.)

2. Build debug APK and run unit & Compose UI tests:

```bash
cd clients/android
./gradlew assembleDebug testDebugUnitTest
```

## Demo / Screenshot QA Launch Mode (`DEBUG` builds only)

Launch any synthetic zero-PII demo scene directly via `adb`:

```bash
adb shell am start -n io.alkem.messenger/.MainActivity \
  --es demo_scene phone-chats \
  --es demo_appearance dark
```

Supported scenes: `phone-chats`, `phone-timeline`, `phone-activity`, `phone-settings`, `tablet-medium`, `tablet-wide`.
