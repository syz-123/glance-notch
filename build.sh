#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
destination="${1:-$PWD/build}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
app="$destination/Glance.app"
if [[ -e "$app" ]]; then
    printf 'Use an empty build destination. Existing app: %s\n' "$app" >&2
    exit 1
fi
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Glance.app/Contents/MacOS"
cp -X Info.plist "$scratch/Glance.app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx26.0 \
    -module-cache-path "$scratch/cache" main.swift -o "$scratch/Glance.app/Contents/MacOS/Glance"
TZ=Asia/Shanghai "$scratch/Glance.app/Contents/MacOS/Glance" --self-test
codesign --force --sign - "$scratch/Glance.app"
codesign --verify --strict "$scratch/Glance.app"
ditto --noextattr "$scratch/Glance.app" "$app"
xattr -cr "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
