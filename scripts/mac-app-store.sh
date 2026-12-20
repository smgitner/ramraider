#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo="$PWD"
build_root="$repo/build/app-store"
project="$repo/RamRaider.xcodeproj"
plist_buddy=/usr/libexec/PlistBuddy

fail() {
    printf 'RamRaider App Store build: %s\n' "$*" >&2
    exit 1
}

verify_app() {
    local app="$1" entitlements="$2"
    [[ -x "$app/Contents/MacOS/RamRaider" ]] || fail "Archive is missing RamRaider."
    [[ ! -e "$app/Contents/MacOS/ramraider-mcp" ]] || fail "Store app contains the MCP server."
    [[ -s "$app/Contents/Resources/AppIcon.icns" ]] || fail "Store app is missing its icon."
    /usr/bin/plutil -lint "$app/Contents/Resources/PrivacyInfo.xcprivacy"
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/codesign -d --xml --entitlements - "$app" > "$entitlements"
    [[ "$("$plist_buddy" -c 'Print :com.apple.security.app-sandbox' "$entitlements")" == true ]] ||
        fail "App Sandbox entitlement is missing."
    [[ "$("$plist_buddy" -c 'Print :com.apple.security.network.client' "$entitlements")" == true ]] ||
        fail "Local model API connections require the network client entitlement."
    [[ "$("$plist_buddy" -c 'Print :LSUIElement' "$app/Contents/Info.plist")" == true ]] ||
        fail "Store app should run from the menu bar."
    /usr/bin/lipo -verify_arch arm64 "$app/Contents/MacOS/RamRaider"
}

action="${1:-}"
case "$action" in
    check|package) ;;
    *) fail "Usage: /bin/bash scripts/mac-app-store.sh {check|package}" ;;
esac
[[ "$(uname -m)" == arm64 ]] || fail "Run on an Apple Silicon Mac."
/usr/bin/xcodebuild -version
team="${RAMRAIDER_APP_STORE_TEAM_ID:-}"
if [[ "$action" == package ]]; then
    if [[ -z "$team" && -f "$build_root/team-id" ]]; then
        team="$(< "$build_root/team-id")"
    fi
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] ||
        fail "Enter your Apple Developer Team ID in build/app-store/team-id. See docs/mac-app-store.md."
fi

mkdir -p "$build_root"
run_dir="$(mktemp -d "$build_root/$action.XXXXXXXX")"
printf 'Build output: %s\n' "$run_dir"
xcode=(/usr/bin/xcodebuild -project "$project")
archive="$run_dir/RamRaider.xcarchive"
app="$archive/Products/Applications/RamRaider.app"

if [[ "$action" == check ]]; then
    "${xcode[@]}" -quiet -scheme RamRaider -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$run_dir/Tests" test
    "${xcode[@]}" -quiet -scheme RamRaiderStore -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$run_dir/Store" \
        -archivePath "$archive" RAMRAIDER_STORE_SMOKE_CONDITION=RAMRAIDER_STORE_SMOKE archive
    verify_app "$app" "$run_dir/entitlements.plist"
    "$app/Contents/MacOS/RamRaider" --render-snapshot sandbox-temp | tee "$run_dir/smoke.txt"
    /usr/bin/grep -Eq '^total=[1-9]' "$run_dir/smoke.txt" || fail "No live memory sample."
    printf 'Store check passed. The ad-hoc test archive is at %s\n' "$archive"
    exit 0
fi

"${xcode[@]}" -scheme RamRaiderStore -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$run_dir/Store" \
    -archivePath "$archive" DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic \
    CODE_SIGN_IDENTITY='Apple Development' archive
verify_app "$app" "$run_dir/entitlements.plist"

/usr/bin/plutil -create xml1 "$run_dir/ExportOptions.plist"
/usr/bin/plutil -insert method -string app-store-connect "$run_dir/ExportOptions.plist"
/usr/bin/plutil -insert destination -string export "$run_dir/ExportOptions.plist"
/usr/bin/plutil -insert signingStyle -string automatic "$run_dir/ExportOptions.plist"
/usr/bin/plutil -insert teamID -string "$team" "$run_dir/ExportOptions.plist"
/usr/bin/plutil -insert manageAppVersionAndBuildNumber -bool NO "$run_dir/ExportOptions.plist"
/usr/bin/xcodebuild -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$run_dir/ExportOptions.plist" -exportPath "$run_dir/export"

packages=("$run_dir/export/"*.pkg)
[[ "${#packages[@]}" == 1 && -f "${packages[0]}" ]] || fail "Expected one exported installer package."
package="${packages[0]}"
/usr/sbin/pkgutil --check-signature "$package" | tee "$run_dir/package-signature.txt"
/usr/bin/grep -Eq '(3rd Party Mac Developer Installer|Mac Installer Distribution):' \
    "$run_dir/package-signature.txt" || fail "Installer is missing a Mac App Store distribution signature."
/usr/sbin/pkgutil --expand-full "$package" "$run_dir/payload"
packaged_app="$(find "$run_dir/payload" -type d -name RamRaider.app -print -quit)"
[[ -n "$packaged_app" ]] || fail "Exported installer is missing the RamRaider app."
verify_app "$packaged_app" "$run_dir/package-entitlements.plist"
printf 'Verified Mac App Store installer: %s\n' "$package"
open -R "$package"
