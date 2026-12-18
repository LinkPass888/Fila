#!/usr/bin/env bash
# Package the sandboxed Fila.app as a Payload/ .ipa for AltStore, SideStore
# and Sideloadly. Ad-hoc signed with only the configured App Group entitlement
# and no jailbreak entitlements: the user's own certificate is applied at
# install time, and the signer must provision the shared group for the app and
# its extension. Override APP_GROUP_IDENTIFIER in Developer*.xcconfig as needed.

set -Eeuo pipefail

if [[ "$#" -ne 3 ]]; then
    echo "usage: $0 <app> <output-archive> <version>" >&2
    exit 64
fi

app_bundle="$1"
scripts="$(cd "$(dirname "$0")" && pwd -P)"
output_archive="$2"
version="$3"

build_identity="$(python3 "$scripts/build-package-inputs.py" --products Fila.app verify "$(dirname "$app_bundle")")"
[[ "$app_bundle" -ef "$(dirname "$app_bundle")/Fila.app" ]] || { echo "error: app differs from the verified build" >&2; exit 65; }

[[ "$output_archive" == *.ipa ]] || { echo "error: output must end in .ipa" >&2; exit 64; }
[[ -d "$app_bundle" && -f "$app_bundle/Info.plist" ]] || { echo "error: incomplete app bundle" >&2; exit 66; }
[[ "$version" =~ ^[0-9A-Za-z.+:~_-]+$ ]] || { echo "error: invalid version" >&2; exit 64; }

app_executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_bundle/Info.plist")"
bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_bundle/Info.plist")"
[[ "$bundle_identifier" == wiki.qaq.fila && -x "$app_bundle/$app_executable" ]] || {
    echo "error: unexpected app identity" >&2
    exit 65
}

# The archive version comes from Version.xcconfig, which is also what the app
# was built with — refuse to ship a disagreement.
app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_bundle/Info.plist")"
[[ "$app_version" == "$version" ]] || {
    echo "error: app version '$app_version' does not match archive version '$version'" >&2
    exit 65
}

output_name="$(basename "$output_archive")"
mkdir -p "$(dirname "$output_archive")"
output_directory="$(cd "$(dirname "$output_archive")" && pwd -P)"
output_archive="$output_directory/$output_name"
staging="$(mktemp -d "${TMPDIR:-/tmp}/fila-ipa.XXXXXX")"
publication="$(mktemp -d "$output_directory/.fila-package.XXXXXX")"
temporary_archive="$publication/$output_name"
signed_entitlements="$(mktemp "${TMPDIR:-/tmp}/fila-ipa-entitlements.XXXXXX")"
trap 'rm -rf "$staging" "$publication"; rm -f "$temporary_archive" "$signed_entitlements"' EXIT
chmod 0755 "$staging"

payload_app="$staging/Payload/Fila.app"
mkdir -p "$(dirname "$payload_app")"
/usr/bin/ditto "$app_bundle" "$payload_app"
rm -rf "$payload_app/_CodeSignature"
rm -f "$payload_app/embedded.mobileprovision"

bash "$(dirname "$0")/sign-extensions.sh" "$payload_app"
python3 "$(dirname "$0")/resolve-app-group-entitlements.py" "$(dirname "$0")/../Packaging/AppGroup.entitlements" "$payload_app/Info.plist" "$staging/app-entitlements.plist"
bash "$(dirname "$0")/sign-frameworks.sh" "$payload_app"
ldid -S"$staging/app-entitlements.plist" -Cadhoc "$payload_app/$app_executable"
bash "$(dirname "$0")/verify-save-action.sh" "$payload_app"
ldid -e "$payload_app/$app_executable" >"$signed_entitlements"

# Read the entitlements back out of the signed binary: losing one or keeping a
# private one does not break the build, it breaks the app at install time.
if [[ -s "$signed_entitlements" ]] \
    && /usr/libexec/PlistBuddy -c 'Print' "$signed_entitlements" 2>/dev/null | grep -qE 'platform-application|com\.apple\.private|wiki\.qaq\.fila\.client|mach-lookup'; then
    echo "error: the sideloaded ipa must carry no jailbreak entitlements" >&2
    exit 65
fi

(cd "$staging" && zip -qry "$temporary_archive" Payload)
bash "$scripts/verify-ipa.sh" "$temporary_archive" "$version"
[[ "$build_identity" == "$(python3 "$scripts/build-package-inputs.py" --products Fila.app verify "$(dirname "$app_bundle")")" ]] || {
    echo "error: build changed during packaging; package the new build again" >&2
    exit 65
}
python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$temporary_archive" "$output_archive"
echo "Packaged Fila (ipa): $output_archive"
shasum -a 256 "$output_archive"
