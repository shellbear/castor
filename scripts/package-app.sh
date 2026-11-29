#!/usr/bin/env bash
# Build the release app and lay out what ships: build/release/Castor.app with
# the `castor` launcher next to it. The launcher finds the bundle beside
# itself, so the two travel together (release archives, `make install`,
# the Homebrew formula).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | tr -d '" ')
OUT=build/release

xcodegen generate --quiet
# Xcode's own signing is skipped (CI has no keychain identity to offer it);
# the bundle is signed once, below, after it is copied into place.
# --universal builds an arm64+x86_64 fat binary (used by the release CI).
if [[ "${1:-}" == "--universal" ]]; then
    xcodebuild -project Castor.xcodeproj -scheme Castor -configuration Release \
        -derivedDataPath build -quiet CODE_SIGNING_ALLOWED=NO \
        ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
else
    xcodebuild -project Castor.xcodeproj -scheme Castor -configuration Release \
        -derivedDataPath build -quiet CODE_SIGNING_ALLOWED=NO build
fi

rm -rf "$OUT"
mkdir -p "$OUT"
ditto build/Build/Products/Release/Castor.app "$OUT/Castor.app"
install -m 755 bin/castor "$OUT/castor"
# Ad-hoc signature: enough for Apple Silicon to run it and for a stable
# Local Network permission prompt; no Developer ID involved.
codesign --force --sign - "$OUT/Castor.app" 2>/dev/null
echo "built $OUT/Castor.app (v${VERSION})"
