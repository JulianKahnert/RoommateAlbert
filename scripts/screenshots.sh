#!/usr/bin/env bash
# Captures the App Store screenshot set: `ScreenshotTests`' five cases, both locales, on the
# iPhone Air and iPad Pro 13-inch (M5) simulators — 20 PNGs written by the app itself
# (`ScreenshotOutput.write`) into assets/screenshots/<locale>/<iphone|ipad>/.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project="${repo_root}/App/RoommateAlbert.xcodeproj"
pinned_runtime="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
cases_per_locale=5
locales=("de-DE" "en-US")

# Falls back to the newest installed iOS runtime when the pinned one is not present, so the
# script still runs on a machine that has not downloaded Xcode 27's simulator content.
runtime="$pinned_runtime"
if ! xcrun simctl list runtimes | grep -q "$pinned_runtime"; then
    runtime="$(xcrun simctl list runtimes available -j |
        jq -r '[.runtimes[] | select(.platform == "iOS")] | sort_by(.version) | last | .identifier')"
    echo "warning: $pinned_runtime is not installed, falling back to $runtime" >&2
fi

# macOS ships bash 3.2 as /bin/bash (no associative arrays), so the two lookups below are a
# `case`, not a `declare -A`.
device_type() {
    case "$1" in
        "iPhone Air") echo "com.apple.CoreSimulator.SimDeviceType.iPhone-Air" ;;
        "iPad Pro 13-inch (M5)") echo "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB" ;;
    esac
}

device_folder() {
    case "$1" in
        "iPhone Air") echo "iphone" ;;
        "iPad Pro 13-inch (M5)") echo "ipad" ;;
    esac
}

find_udid() {
    xcrun simctl list devices available -j | jq -r --arg runtime "$runtime" --arg name "$1" \
        '.devices[$runtime][]? | select(.name == $name) | .udid // empty'
}

finished_sets=()
for name in "iPhone Air" "iPad Pro 13-inch (M5)"; do
    udid="$(find_udid "$name")"
    if [[ -z "$udid" ]]; then
        udid="$(xcrun simctl create "$name" "$(device_type "$name")" "$runtime")"
        echo "created $name ($udid) on $runtime"
    fi
    xcrun simctl boot "$udid" 2>/dev/null || true
    # A bare "9:41" is not a valid ISO date string, so simctl silently leaves the DATE portion on
    # the real device clock — an iPad's status bar shows it. Milliseconds are required for the ISO
    # parser; a plain "…:00Z" is rejected the same way.
    xcrun simctl status_bar "$udid" override --time "2026-01-01T09:41:00.000Z" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3

    since=$(date +%s)
    xcodebuild test -project "$project" -scheme Screenshots -destination "platform=iOS Simulator,id=$udid"

    folder="$(device_folder "$name")"
    for locale in "${locales[@]}"; do
        dir="${repo_root}/assets/screenshots/${locale}/${folder}"
        # `xcodebuild test` exits 0 even having run zero tests, so freshness — not the exit code —
        # is what proves this run, and not a stale one, wrote the files.
        count=0
        stale=0
        while IFS= read -r file; do
            [[ -z "$file" ]] && continue
            count=$((count + 1))
            modified=$(stat -f %m "$file")
            (( modified >= since )) || stale=$((stale + 1))
        done < <(find "$dir" -maxdepth 1 -name '*.png' 2>/dev/null)
        if [[ "$count" -ne "$cases_per_locale" || "$stale" -ne 0 ]]; then
            echo "error: ${dir} has ${count} PNG(s) (expected ${cases_per_locale}), ${stale} not rewritten by this run" >&2
            exit 1
        fi
        finished_sets+=("$dir")
    done
done

echo "Finished sets:"
printf '  %s\n' "${finished_sets[@]}"
