#!/usr/bin/env bash
# Ubuntu 24.04 CI only. Keep the two Swift release archives in step with the apps'
# ci-install-swift-android.sh. The staging script checks the compiler, SDK and target.
set -euo pipefail

: "${ANDROID_NDK_HOME:?Set up Android NDK 27 first}"
: "${RUNNER_TEMP:?Run on a disposable CI runner}"
: "${GITHUB_ENV:?Missing CI environment file}"
: "${GITHUB_PATH:?Missing CI path file}"
version=6.3.3
release="swift-$version-RELEASE"
base_url="https://download.swift.org/swift-$version-release"
toolchain="$release-ubuntu24.04.tar.gz"
sdk_id="${release}_android"
sdk="$sdk_id.artifactbundle.tar.gz"
archives="$RUNNER_TEMP/swift-android-archives"
mkdir -p "$archives"

# Cache compressed downloads only. Check both restored and fresh files before unpacking.
archive() {
  local url="$1" checksum="$2" file="$archives/${1##*/}"
  if [[ ! -f "$file" ]]; then
    curl -fsSL --retry 3 -o "$file" "$url"
  fi
  printf '%s  %s\n' "$checksum" "$file" | sha256sum --check -
}

if swift --version 2>/dev/null | grep -Fq "Swift version $version "; then
  # Resolve the runner's symlink to find LLVM, but invoke the driver as swift.
  bin="$(dirname "$(readlink -f "$(command -v swift)")")"
else
  archive "$base_url/ubuntu2404/$release/$toolchain" \
    da8272a5fddccd65b1529ed0e52e04526e2eadd4237d58d6220efeb973c6cd19
  mkdir -p "$RUNNER_TEMP/$release"
  tar -xzf "$archives/$toolchain" -C "$RUNNER_TEMP/$release" --strip-components=1
  bin="$RUNNER_TEMP/$release/usr/bin"
fi
export PATH="$bin:$PATH"
echo "$bin" >> "$GITHUB_PATH"

archive "$base_url/android-sdk/$release/$sdk" \
  d160cc3206dd1886dae3fef2337af5e25ec034692cd0ec225721c56cc69da7f5

# The runner's ANDROID_NDK_ROOT overrides the Swift SDK's runtime search paths. Recreate
# the SDK's NDK symlink on each runner, including on an archive cache hit.
unset ANDROID_NDK_ROOT

# SwiftPM has crashed during installation on hosted runners. As in the apps,
# keep a complete install or retry once, in a fresh directory, after a partial one.
install_sdk() {
  sdks="$(mktemp -d "$RUNNER_TEMP/swift-sdks.XXXXXX")" || return 1
  sdk_home="$sdks/$sdk_id.artifactbundle/swift-android"
  "$bin/swift" sdk install --swift-sdks-path "$sdks" "$archives/$sdk" || {
    [[ -x "$sdk_home/scripts/setup-android-sdk.sh" ]] &&
      "$bin/swift" sdk list --swift-sdks-path "$sdks" | grep -Fxq "$sdk_id"
  }
}
if ! install_sdk; then
  echo "Incomplete Swift SDK installation, retrying from the verified archive" >&2
  install_sdk
fi
(cd "$sdk_home" && ./scripts/setup-android-sdk.sh)

{
  echo "SWIFT_INSTALLATION=${bin%/bin}"
  echo "SWIFT_ANDROID_SDK_ID=$sdk_id"
  echo "SWIFT_ANDROID_SDKS_PATH=$sdks"
  echo "ANDROID_NDK_HOME=$ANDROID_NDK_HOME"
  echo "ANDROID_NDK_ROOT="
} >> "$GITHUB_ENV"
