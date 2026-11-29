#!/bin/sh
# Point the Homebrew formula (shellbear/tap/castor) at a published release.
#
#   ./scripts/update-tap.sh            # version from project.yml
#   ./scripts/update-tap.sh 0.2.0      # explicit version
#   ./scripts/update-tap.sh --dry-run  # show the formula diff, change nothing
#
# Reads the release's checksums.txt (so the GitHub release must already exist),
# rewrites the formula's version, URLs and per-arch sha256, then commits and
# pushes the tap. Uses your own git/gh credentials; nothing runs in CI. If the
# tap has no castor formula yet, the first run creates it.
#
# The tap checkout defaults to Homebrew's own clone; override with TAP_DIR.
set -eu

cd "$(dirname "$0")/.."

dry_run=0
version=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=1 ;;
    -*) echo "usage: update-tap.sh [--dry-run] [X.Y.Z]" >&2; exit 64 ;;
    *) version="$arg" ;;
  esac
done
[ -n "$version" ] || version="$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | tr -d '" ')"
tag="v$version"

tap_dir="${TAP_DIR:-$(brew --repository shellbear/tap 2>/dev/null || true)}"
formula="$tap_dir/Formula/castor.rb"
if [ ! -d "$tap_dir/Formula" ]; then
  echo "error: no tap checkout at $tap_dir (run 'brew tap shellbear/tap' or set TAP_DIR)" >&2
  exit 1
fi

checksums="$(gh release download "$tag" --repo shellbear/castor --pattern checksums.txt --output -)" || {
  echo "error: release $tag has no checksums.txt yet (has the Release workflow finished?)" >&2
  exit 1
}
sha_for() {
  printf '%s\n' "$checksums" | awk -v f="castor-$tag-$1.tar.gz" '$2 == f { print $1 }'
}
arm_sha="$(sha_for arm64)"
intel_sha="$(sha_for x86_64)"
if [ -z "$arm_sha" ] || [ -z "$intel_sha" ]; then
  echo "error: checksums.txt for $tag is missing the arm64 or x86_64 archive" >&2
  exit 1
fi

if [ -n "$(git -C "$tap_dir" status --porcelain)" ]; then
  echo "error: $tap_dir has uncommitted changes" >&2
  exit 1
fi
git -C "$tap_dir" pull --quiet --ff-only

desc="Stream any video from your Mac to Apple TV and Chromecast"

tmp="$(mktemp)"
base="$(mktemp)"
trap 'rm -f "$tmp" "$base"' EXIT

# The formula as it stands, or, for the very first release, the skeleton the
# rewrite below fills in.
if [ -f "$formula" ]; then
  cat "$formula" > "$base"
else
  cat > "$base" <<'FORMULA'
class Castor < Formula
  desc ""
  homepage "https://github.com/shellbear/castor"
  version "0.0.0"
  license "MIT"

  depends_on macos: :sonoma

  on_arm do
    url "https://github.com/shellbear/castor/releases/download/v0.0.0/castor-v0.0.0-arm64.tar.gz"
    sha256 ""
  end

  on_intel do
    url "https://github.com/shellbear/castor/releases/download/v0.0.0/castor-v0.0.0-x86_64.tar.gz"
    sha256 ""
  end

  def install
    bin.install "castor"
    # Castor is a menu bar app. The `castor` launcher opens the bundle and
    # forwards commands to it; it looks for Castor.app in the keg root.
    # The bundle carries its own LGPL ffmpeg, so nothing else is needed.
    prefix.install "Castor.app"
  end

  def caveats
    <<~EOS
      Castor lives in the menu bar. Start it with:
        castor
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/castor --version")
  end
end
FORMULA
fi

awk -v version="$version" -v arm="$arm_sha" -v intel="$intel_sha" -v desc="$desc" '
  /^[[:space:]]*desc "/      { sub(/"[^"]*"/, "\"" desc "\"") }
  /^[[:space:]]*on_arm do/   { arch = "arm" }
  /^[[:space:]]*on_intel do/ { arch = "intel" }
  /^[[:space:]]*end/         { arch = "" }
  /^[[:space:]]*version "/   { sub(/"[^"]*"/, "\"" version "\"") }
  /^[[:space:]]*url "/ {
    gsub(/download\/v[0-9.]+\/castor-v[0-9.]+-/, "download/v" version "/castor-v" version "-")
  }
  /^[[:space:]]*sha256 "/ && arch == "arm"   { sub(/"[^"]*"/, "\"" arm "\"") }
  /^[[:space:]]*sha256 "/ && arch == "intel" { sub(/"[^"]*"/, "\"" intel "\"") }
  { print }
' "$base" > "$tmp"

if [ -f "$formula" ] && cmp -s "$tmp" "$formula"; then
  echo "tap already serves castor $version"
  exit 0
fi

if [ "$dry_run" -eq 1 ]; then
  if [ -f "$formula" ]; then
    diff -u "$formula" "$tmp" || true
  else
    cat "$tmp"
  fi
  echo "(dry run: formula not changed)"
  exit 0
fi

cat "$tmp" > "$formula"
git -C "$tap_dir" add Formula/castor.rb
git -C "$tap_dir" commit --quiet -m "castor $version" Formula/castor.rb
git -C "$tap_dir" push --quiet
echo "tap updated: brew install shellbear/tap/castor now installs $version"
