#!/usr/bin/env bash
# Host JVM CheckJNI proof of the Swift upcall path using the NDK's C interface.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
ndk="${ANDROID_NDK_HOME:-$sdk/ndk/28.2.13676358}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/opencine-jni.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
testdir="$root/Android/nikon/src/test/jni"
cp "$ndk"/toolchains/llvm/prebuilt/*/sysroot/usr/include/jni.h "$scratch/"
printf 'module OpenCineJNI { header "jni.h" export * }\n' >"$scratch/module.modulemap"
swiftc -swift-version 6 -strict-concurrency=complete -DOPENCINE_JNI_HOST_TEST -I "$scratch" \
    -emit-library -o "$scratch/callbacks.so" \
    "$root/Sources/OpenCineJNISupport/JNIPlumbing.swift" "$testdir/CheckedCallbacks.swift"
javac -d "$scratch" "$testdir/CheckedCallbacks.java"
java --enable-native-access=ALL-UNNAMED -Xcheck:jni -Xmx32m -cp "$scratch" CheckedCallbacks "$scratch/callbacks.so"
printf 'Swift JNI callback regression passed.\n'
