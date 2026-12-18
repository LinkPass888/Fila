#!/usr/bin/env bash
# Verify a packaged Fila .ipa: payload layout, bundle identity, the icon, and
# the entitlements read back out of the signed executable. An ipa that kept a
# private entitlement cannot be re-signed by the user's free developer account,
# which surfaces at install time as an error about nothing the user can act on.

set -Eeuo pipefail

if [[ "$#" -ne 2 ]]; then
    echo "usage: $0 <archive> <version>" >&2
    exit 64
fi

archive="$1"
version="$2"

[[ -f "$archive" ]] || { echo "error: missing archive: $archive" >&2; exit 66; }
[[ "$archive" == *.ipa ]] || { echo "error: expected a .ipa" >&2; exit 64; }

fail() { echo "error: $*" >&2; exit 65; }

expect() {
    local label="$1" actual="$2" wanted="$3"
    [[ "$actual" == "$wanted" ]] || fail "$label is '$actual', expected '$wanted'"
}

# A sideloaded app has no way to run a daemon, so the archive carries only the
# app payload.
contents="$(unzip -Z1 "$archive")"
grep -qE '^Payload/Fila\.app/Fila$' <<<"$contents" || fail "archive is missing Payload/Fila.app/Fila"
grep -qE 'filad|LaunchDaemons' <<<"$contents" && fail "archive ships the daemon, which nothing here can run"
while IFS= read -r path; do
    [[ -z "$path" || "$path" == Payload/* ]] || fail "archive ships '$path' outside Payload/"
done <<<"$contents"

payload_root="$(mktemp -d "${TMPDIR:-/tmp}/fila-verify-ipa.XXXXXX")"
signed_entitlements="$(mktemp "${TMPDIR:-/tmp}/fila-verify-ipa-entitlements.XXXXXX")"
trap 'rm -rf "$payload_root"; rm -f "$signed_entitlements"' EXIT
unzip -qq "$archive" -d "$payload_root"

app="$payload_root/Payload/Fila.app"
info="$app/Info.plist"
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$info" 2>/dev/null || true; }

expect "CFBundleIdentifier" "$(plist_value CFBundleIdentifier)" "wiki.qaq.fila"
expect "CFBundleShortVersionString" "$(plist_value CFBundleShortVersionString)" "$version"

# The icon is two halves and shipping one of them shows a blank tile: actool
# writes the artwork into Assets.car, and CFBundleIconName is what points
# SpringBoard at it.
[[ -f "$app/Assets.car" ]] || fail "app bundle is missing Assets.car"
# The WebDAV server's browser page is static files the Build Web UI phase
# copies in; without them a browser gets 404 while Finder mounts fine.
for file in index.html app.js app.css; do
    [[ -f "$app/WebUI/$file" ]] || fail "app bundle is missing WebUI/$file"
done
# Nested, not top level: with GENERATE_INFOPLIST_FILE the key Xcode actually
# writes is CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName, and reading the
# top-level spelling fails on a bundle whose icon is perfectly fine.
expect "App icon" \
    "$(plist_value CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName)" \
    "AppIcon"

# Without these the sandboxed build has no way to reach a file at all: the app's
# own container never appears in Files.app, and documents open as copies.
for key in UIFileSharingEnabled LSSupportsOpeningDocumentsInPlace; do
    expect "$key" "$(plist_value "$key")" "true"
done

executable="$(plist_value CFBundleExecutable)"
ldid -e "$app/$executable" >"$signed_entitlements" 2>/dev/null || : >"$signed_entitlements"

entitlements="$(/usr/libexec/PlistBuddy -c 'Print' "$signed_entitlements" 2>/dev/null || true)"
for entitlement in platform-application com.apple.private.security.no-sandbox \
    com.apple.private.security.storage.AppBundles com.apple.private.security.storage.AppDataContainers \
    com.apple.private.InstallCoordination.allowed com.apple.private.InstallCoordination.uninstall \
    wiki.qaq.fila.client com.apple.security.exception.mach-lookup.global-name
do
    grep -Fq "$entitlement" <<<"$entitlements" \
        && fail "ipa executable carries the jailbreak entitlement '$entitlement'; a free developer account cannot sign it"
done

python3 "$(dirname "$0")/verify-payload.py" "$app" "$version"
bash "$(dirname "$0")/verify-save-action.sh" "$app"
bash "$(dirname "$0")/verify-composition.sh" "$app"
# The same floor audit as the app, its frameworks and its extension: the SDK
# builds what the floor cannot launch without a word.
floor="$(awk -F= '$1 ~ /^[[:space:]]*IPHONEOS_DEPLOYMENT_TARGET[[:space:]]*$/ { gsub(/[[:space:]]/, "", $2); print $2; exit }' \
    "$(dirname "$0")/../Configuration/Base.xcconfig")"
[[ "$floor" =~ ^[0-9]+\.[0-9]+$ ]] || fail "no IPHONEOS_DEPLOYMENT_TARGET in Configuration/Base.xcconfig"
bash "$(dirname "$0")/audit-ios-floor.sh" "$floor" "$app"

echo "Verified $(basename "$archive") (ipa, $(du -h "$archive" | awk '{print $1}'))"
