#!/usr/bin/env bash
# Sign an app bundle and, when Apple credentials are present, notarize it.
#
#   ./scripts/sign-app.sh build/release/Castor.app
#
# Without configuration the bundle gets an ad-hoc signature: it runs, but a
# downloaded copy needs its quarantine flag cleared by hand.
#
# With a Developer ID the result opens on any Mac without warnings:
#   CODESIGN_IDENTITY   "Developer ID Application: Name (TEAMID)", from the keychain
#   NOTARY_KEY_PATH     App Store Connect API key (.p8 file)
#   NOTARY_KEY_ID       its key ID
#   NOTARY_ISSUER_ID    its issuer ID
# Setting only CODESIGN_IDENTITY signs without notarizing.
set -euo pipefail

app="${1:?usage: sign-app.sh path/to/Castor.app}"
identity="${CODESIGN_IDENTITY:--}"

options=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    # Notarization requires the hardened runtime and a secure timestamp.
    options+=(--options runtime --timestamp)
fi

# Inside out: the programs the app runs first, then the app around them.
main="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
for helper in "$app/Contents/MacOS"/*; do
    [[ "$(basename "$helper")" == "$main" ]] && continue
    codesign "${options[@]}" "$helper" 2>/dev/null
done
codesign "${options[@]}" "$app" 2>/dev/null
codesign --verify --strict "$app"

if [[ "$identity" == "-" || -z "${NOTARY_KEY_PATH:-}" ]]; then
    exit 0
fi

archive="$(mktemp -d)/$(basename "$app").zip"
trap 'rm -rf "$(dirname "$archive")"' EXIT
ditto -c -k --keepParent "$app" "$archive"
xcrun notarytool submit "$archive" \
    --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" \
    --wait
# Attach the ticket so the app opens without asking Apple, even offline.
xcrun stapler staple "$app"
echo "notarized $app"
