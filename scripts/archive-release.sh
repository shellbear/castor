#!/usr/bin/env bash
# Turn build/release (from package-app.sh --universal) into the files a
# release publishes: a universal archive, one per architecture, checksums.
#
#   ./scripts/archive-release.sh v0.2.0
#
# Each archive holds `castor` and `Castor.app`. The per-architecture apps are
# cut from the universal one and signed (and notarized, when configured) on
# their own, because a signature covers the exact bytes it was made for.
set -euo pipefail
cd "$(dirname "$0")/../build/release"

tag="${1:?usage: archive-release.sh vX.Y.Z}"
sign="$PWD/../../scripts/sign-app.sh"

rm -rf thin-arm64 thin-x86_64 checksums.txt
rm -f castor-*.tar.gz

# Universal: the fallback + manual-download artifact.
tar -czf "castor-${tag}-universal.tar.gz" castor Castor.app

# Thin slices: half the size; brew serves these via on_arm/on_intel.
for arch in arm64 x86_64; do
    mkdir -p "thin-$arch"
    cp castor "thin-$arch/castor"
    cp -R Castor.app "thin-$arch/Castor.app"
    for program in Castor.app/Contents/MacOS/*; do
        lipo "$program" -thin "$arch" -output "thin-$arch/$program"
    done
    "$sign" "thin-$arch/Castor.app"
    tar -czf "castor-${tag}-${arch}.tar.gz" -C "thin-$arch" castor Castor.app
done

shasum -a 256 castor-*.tar.gz | tee checksums.txt

# Version-less aliases so the README can link
# releases/latest/download/castor-<arch>.tar.gz without hardcoding a version.
# Copied after checksums.txt so it stays version-scoped (the Homebrew tap
# reads the versioned names); the upload glob picks these up.
for arch in universal arm64 x86_64; do
    cp "castor-${tag}-${arch}.tar.gz" "castor-${arch}.tar.gz"
done
