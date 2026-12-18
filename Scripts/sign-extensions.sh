#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 1 ]] || { echo 'usage: sign-extensions.sh <app>' >&2; exit 64; }
app="$1"
scripts="$(cd "$(dirname "$0")" && pwd -P)"
resolved="$(mktemp "${TMPDIR:-/tmp}/fila-appex-sign.XXXXXX")"
trap 'rm -f "$resolved"' EXIT

# One embedded extension today: the share action, with the same standard App
# Group as the containing app and its own bundle identity. The loop stays so
# a second appex is one entry rather than a rewrite.
for entry in 'FilaSaveAction:Save action'; do
    appex="${entry%%:*}"
    label="${entry#*:}"
    bundle="$app/PlugIns/$appex.appex"
    [[ -x "$bundle/$appex" ]] || { echo "error: embedded $label is missing" >&2; exit 65; }
    template="$scripts/../Packaging/AppGroup.entitlements"
    python3 "$scripts/resolve-app-group-entitlements.py" "$template" "$app/Info.plist" "$resolved"
    rm -rf "$bundle/_CodeSignature"
    rm -f "$bundle/embedded.mobileprovision"
    ldid -S"$resolved" -Cadhoc "$bundle/$appex"
done
