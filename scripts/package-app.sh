#!/usr/bin/env bash
# Build the release app and lay out what ships: build/release/Castor.app with
# the `castor` launcher next to it. The launcher finds the bundle beside
# itself, so the two travel together (release archives, `make install`,
# the Homebrew formula).
#
#   ./scripts/package-app.sh                             # this Mac's architecture
#   ./scripts/package-app.sh --universal                 # arm64 + x86_64
#   ./scripts/package-app.sh --universal --with-ffmpeg   # what releases ship
#
# --with-ffmpeg puts Castor's own ffmpeg and ffprobe inside the app
# (scripts/build-ffmpeg.sh), so it needs nothing else installed.
set -euo pipefail
cd "$(dirname "$0")/.."

universal=0
with_ffmpeg=0
for arg in "$@"; do
    case "$arg" in
        --universal) universal=1 ;;
        --with-ffmpeg) with_ffmpeg=1 ;;
        *) echo "usage: package-app.sh [--universal] [--with-ffmpeg]" >&2; exit 64 ;;
    esac
done

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | tr -d '" ')
OUT=build/release

xcodegen generate --quiet
# Xcode's own signing is skipped (CI has no keychain identity to offer it);
# the bundle is signed once, below, after everything is in place.
if [[ $universal -eq 1 ]]; then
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

if [[ $with_ffmpeg -eq 1 ]]; then
    if [[ $universal -eq 1 ]]; then
        ./scripts/build-ffmpeg.sh --universal
    else
        ./scripts/build-ffmpeg.sh
    fi
    # Next to the app's own executable: that is where Castor looks first.
    install -m 755 build/ffmpeg/bin/ffmpeg build/ffmpeg/bin/ffprobe "$OUT/Castor.app/Contents/MacOS/"
    install -m 644 build/ffmpeg/NOTICE.txt "$OUT/Castor.app/Contents/Resources/ffmpeg-NOTICE.txt"
fi

./scripts/sign-app.sh "$OUT/Castor.app"
echo "built $OUT/Castor.app (v${VERSION}$([[ $with_ffmpeg -eq 1 ]] && echo ", with ffmpeg"))"
