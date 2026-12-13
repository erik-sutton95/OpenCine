#!/usr/bin/env bash
# Keeps String Catalogs in step with the strings their sources look up (S13-001).
#
# Every Sources/<Module>/Resources/Localizable.xcstrings is synced from the strings the compiler
# extracts while building that module for the iOS Simulator (String(localized:),
# LocalizedStringResource, LocalizedStringKey and SwiftUI Text keys, with their typed format
# specifiers such as %lld and %@). `xcstringstool sync` adds new keys and marks keys no source uses
# any more as stale; translations already in a catalog are kept.
#
# Usage: scripts/sync-string-catalogs.sh [--check] [--derived-data <dir>] [--no-build] [Module ...]
#        scripts/sync-string-catalogs.sh [--check] --catalog <xcstrings> --objects <dir>
#   --check         write nothing; fail when a catalog lacks a key its sources use.
#   --derived-data  xcodebuild derived data (default: a temporary directory).
#   --no-build      reuse the .stringsdata already in --derived-data.
#   --catalog, --objects  an app's catalog, synced from the .stringsdata under <dir> (its target's
#                   build folder in derived data, such as .../Runner.build); nothing is built.
# macOS with Xcode only (xcodebuild, xcstringstool).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
check=0
build=1
derived=""
app_catalog=""
app_objects=""
modules=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) check=1 ;;
        --no-build) build=0 ;;
        --derived-data) derived="$2"; shift ;;
        --catalog) app_catalog="$2"; shift ;;
        --objects) app_objects="$2"; shift ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) modules+=("$1") ;;
    esac
    shift
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stale=0

# sync_catalog <catalog> <label> <directory holding the .stringsdata>
sync_catalog() {
    local catalog="$1" label="$2" objects="$3" target file missing
    local data=()
    while IFS= read -r file; do data+=("$file"); done < <(find "$objects" -path '*/Objects-normal/*' \
        -name '*.stringsdata' 2>/dev/null | sort)
    [[ ${#data[@]} -gt 0 ]] || { echo "error: no .stringsdata for $label under $objects" >&2; exit 1; }
    target="$catalog"
    if [[ $check -eq 1 ]]; then
        # xcstringstool takes the table name from the file name, so the copy keeps the
        # catalog's own name (Localizable.xcstrings) inside a per-label folder.
        mkdir -p "$work/$label"
        target="$work/$label/$(basename "$catalog")"
        cp "$catalog" "$target"
    fi
    local sync=(xcrun xcstringstool sync "$target")
    for file in "${data[@]}"; do sync+=(--stringsdata "$file"); done
    [[ $check -eq 1 ]] && sync+=(--skip-marking-strings-stale)
    "${sync[@]}" >/dev/null
    if [[ $check -eq 1 ]]; then
        missing="$(comm -13 <(xcrun xcstringstool print "$catalog" | sort) \
            <(xcrun xcstringstool print "$target" | sort))"
        if [[ -n "$missing" ]]; then
            echo "$label: Localizable.xcstrings lacks keys its sources use:" >&2
            echo "$missing" | sed 's/^/  /' >&2
            stale=1
        fi
    fi
}

if [[ -n "$app_catalog" || -n "$app_objects" ]]; then
    [[ -f "$app_catalog" && -d "$app_objects" ]] || {
        echo "error: --catalog needs an existing catalog and --objects an existing directory" >&2; exit 1; }
    sync_catalog "$app_catalog" "$(basename "$(dirname "$app_catalog")")" "$app_objects"
else
    if [[ ${#modules[@]} -eq 0 ]]; then
        while IFS= read -r catalog; do
            module="${catalog#"$root/Sources/"}"
            modules+=("${module%%/*}")
        done < <(find "$root/Sources" -path '*/Resources/Localizable.xcstrings' | sort)
    fi
    [[ -n "$derived" ]] || derived="$work/DerivedData"
    [[ $build -eq 1 || -d "$derived" ]] || { echo "error: --no-build needs --derived-data" >&2; exit 1; }
    for module in "${modules[@]}"; do
        catalog="$root/Sources/$module/Resources/Localizable.xcstrings"
        [[ -f "$catalog" ]] || { echo "error: $module has no Resources/Localizable.xcstrings" >&2; exit 1; }
        if [[ $build -eq 1 ]]; then
            (cd "$root" && xcodebuild -quiet -scheme "$module" -destination 'generic/platform=iOS Simulator' \
                -derivedDataPath "$derived" SWIFT_EMIT_LOC_STRINGS=YES build >/dev/null)
        fi
        # Xcode 27 names a package target's build folder <Module>-t.build, Xcode 26 <Module>.build.
        objects="$(find "$derived/Build/Intermediates.noindex" -type d \
            \( -name "$module-t.build" -o -name "$module.build" \) -print -quit 2>/dev/null || true)"
        [[ -n "$objects" ]] || { echo "error: $module was not built in $derived" >&2; exit 1; }
        sync_catalog "$catalog" "$module" "$objects"
    done
fi
if [[ $stale -eq 1 ]]; then
    echo "Run scripts/sync-string-catalogs.sh and commit the catalogs." >&2
    exit 1
fi
