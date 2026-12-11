#!/usr/bin/env bash
# Keeps each module's String Catalog in step with the strings its sources look up (S13-001).
#
# Every Sources/<Module>/Resources/Localizable.xcstrings is synced from the strings the compiler
# extracts while building that module for the iOS Simulator (String(localized:),
# LocalizedStringResource, LocalizedStringKey and SwiftUI Text keys, with their typed format
# specifiers such as %lld and %@). `xcstringstool sync` adds new keys and marks keys no source uses
# any more as stale; translations already in a catalog are kept.
#
# Usage: scripts/sync-string-catalogs.sh [--check] [--derived-data <dir>] [--no-build] [Module ...]
#   --check         write nothing; fail when a catalog lacks a key its sources use.
#   --derived-data  xcodebuild derived data (default: a temporary directory).
#   --no-build      reuse the .stringsdata already in --derived-data.
# macOS with Xcode only (xcodebuild, xcstringstool).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
check=0
build=1
derived=""
modules=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) check=1 ;;
        --no-build) build=0 ;;
        --derived-data) derived="$2"; shift ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) modules+=("$1") ;;
    esac
    shift
done
if [[ ${#modules[@]} -eq 0 ]]; then
    while IFS= read -r catalog; do
        module="${catalog#"$root/Sources/"}"
        modules+=("${module%%/*}")
    done < <(find "$root/Sources" -path '*/Resources/Localizable.xcstrings' | sort)
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
[[ -n "$derived" ]] || derived="$work/DerivedData"
[[ $build -eq 1 || -d "$derived" ]] || { echo "error: --no-build needs --derived-data" >&2; exit 1; }

stale=0
for module in "${modules[@]}"; do
    catalog="$root/Sources/$module/Resources/Localizable.xcstrings"
    [[ -f "$catalog" ]] || { echo "error: $module has no Resources/Localizable.xcstrings" >&2; exit 1; }
    if [[ $build -eq 1 ]]; then
        (cd "$root" && xcodebuild -quiet -scheme "$module" -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath "$derived" SWIFT_EMIT_LOC_STRINGS=YES build >/dev/null)
    fi
    data=()
    while IFS= read -r file; do data+=("$file"); done < <(find "$derived/Build/Intermediates.noindex" \
        -path "*/$module-t.build/Objects-normal/*" -name '*.stringsdata' 2>/dev/null | sort)
    [[ ${#data[@]} -gt 0 ]] || { echo "error: no .stringsdata for $module in $derived" >&2; exit 1; }
    target="$catalog"
    if [[ $check -eq 1 ]]; then
        target="$work/$module.xcstrings"
        cp "$catalog" "$target"
    fi
    sync=(xcrun xcstringstool sync "$target")
    for file in "${data[@]}"; do sync+=(--stringsdata "$file"); done
    [[ $check -eq 1 ]] && sync+=(--skip-marking-strings-stale)
    "${sync[@]}" >/dev/null
    if [[ $check -eq 1 ]]; then
        missing="$(comm -13 <(xcrun xcstringstool print "$catalog" | sort) \
            <(xcrun xcstringstool print "$target" | sort))"
        if [[ -n "$missing" ]]; then
            echo "$module: Localizable.xcstrings lacks keys its sources use:" >&2
            echo "$missing" | sed 's/^/  /' >&2
            stale=1
        fi
    fi
done
if [[ $stale -eq 1 ]]; then
    echo "Run scripts/sync-string-catalogs.sh and commit the catalogs." >&2
    exit 1
fi
