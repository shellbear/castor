#!/usr/bin/env bash
# Build the ffmpeg and ffprobe that ship inside Castor.app.
#
#   ./scripts/build-ffmpeg.sh               # this Mac's architecture
#   ./scripts/build-ffmpeg.sh --universal   # arm64 + x86_64 (release builds)
#
# Output: build/ffmpeg/bin/{ffmpeg,ffprobe} and build/ffmpeg/NOTICE.txt.
#
# The build is LGPL (no --enable-gpl, no --enable-nonfree, no external
# libraries), so the binaries can ship next to an MIT app; the script fails if
# configure reports any other license. It contains every native decoder and
# demuxer, and only the encoders, muxers and filters Castor's pipeline uses:
# VideoToolbox and AudioToolbox do the encoding.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
URL="https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"
DEPLOYMENT_TARGET=14.0

OUT="$PWD/build/ffmpeg"
SRC="$OUT/src/ffmpeg-$VERSION"
HOST_ARCH="$(uname -m)"
ARCHS=("$HOST_ARCH")
[[ "${1:-}" == "--universal" ]] && ARCHS=(arm64 x86_64)

CONFIGURE_FLAGS=(
    --disable-autodetect
    --enable-videotoolbox --enable-audiotoolbox
    --enable-zlib --enable-bzlib --enable-iconv
    # With autodetection off, configure enables iconv without linking it.
    --extra-libs=-liconv
    --enable-static --disable-shared
    --disable-debug --disable-doc --disable-ffplay
    --disable-network --disable-avdevice
    --disable-protocols --enable-protocol=file,pipe
    --disable-encoders --enable-encoder=h264_videotoolbox,hevc_videotoolbox,aac,aac_at,webvtt
    --disable-muxers --enable-muxer=hls,mp4,webvtt
    --disable-filters
    --enable-filter=overlay,scale,scale_vt,transpose_vt,format,hwdownload,hwupload,null,anull
    --enable-filter=aresample,aformat,trim,atrim,setpts,asetpts,transpose,hflip,vflip,fps
)

mkdir -p "$OUT/src"
if [[ ! -d "$SRC" ]]; then
    archive="$OUT/src/ffmpeg-$VERSION.tar.xz"
    [[ -f "$archive" ]] || curl -fsSL "$URL" -o "$archive"
    echo "$SHA256  $archive" | shasum -a 256 -c - >/dev/null || {
        echo "error: $archive does not match the pinned checksum" >&2
        rm -f "$archive"
        exit 1
    }
    tar -xf "$archive" -C "$OUT/src"
fi

for arch in "${ARCHS[@]}"; do
    prefix="$OUT/$arch"
    if [[ -x "$prefix/bin/ffmpeg" && -x "$prefix/bin/ffprobe" ]]; then
        echo "ffmpeg $VERSION ($arch) already built"
        continue
    fi
    cross=()
    if [[ "$arch" != "$HOST_ARCH" ]]; then
        cross=(--enable-cross-compile --target-os=darwin)
    fi
    if [[ "$arch" == "x86_64" ]] && ! command -v nasm >/dev/null; then
        echo "error: the x86_64 build needs nasm for its assembly (brew install nasm)" >&2
        exit 1
    fi
    builddir="$OUT/obj-$arch"
    rm -rf "$builddir" "$prefix"
    mkdir -p "$builddir"
    echo "building ffmpeg $VERSION ($arch)…"
    (
        cd "$builddir"
        "$SRC/configure" \
            --prefix="$prefix" --arch="$arch" --cc="clang -arch $arch" \
            --extra-cflags="-mmacosx-version-min=$DEPLOYMENT_TARGET" \
            --extra-ldflags="-mmacosx-version-min=$DEPLOYMENT_TARGET" \
            ${cross[@]+"${cross[@]}"} "${CONFIGURE_FLAGS[@]}" >configure.log
        license="$(sed -n 's/^#define FFMPEG_LICENSE "\(.*\)"/\1/p' config.h)"
        if [[ "$license" != "LGPL version 2.1 or later" ]]; then
            echo "error: configure produced a '$license' build; Castor ships LGPL only" >&2
            exit 1
        fi
        make -j"$(sysctl -n hw.ncpu)" >make.log 2>&1 || { tail -30 make.log >&2; exit 1; }
        make install >>make.log 2>&1
    )
    rm -rf "$builddir"
done

mkdir -p "$OUT/bin"
for tool in ffmpeg ffprobe; do
    if [[ ${#ARCHS[@]} -gt 1 ]]; then
        lipo -create "$OUT/arm64/bin/$tool" "$OUT/x86_64/bin/$tool" -output "$OUT/bin/$tool"
    else
        cp "$OUT/${ARCHS[0]}/bin/$tool" "$OUT/bin/$tool"
    fi
done

cat > "$OUT/NOTICE.txt" <<NOTICE
Castor includes the programs "ffmpeg" and "ffprobe" from the FFmpeg project
(https://ffmpeg.org), version $VERSION, unmodified, licensed under the GNU Lesser
General Public License version 2.1 or later. They are separate programs that
Castor runs; they are not linked into Castor.

Source code: $URL
SHA-256:     $SHA256

They were configured with:

  ./configure ${CONFIGURE_FLAGS[*]}

To use a different build, replace the two files in Castor.app/Contents/MacOS,
or set CASTOR_FFMPEG_DIR to a folder containing ffmpeg and ffprobe.

The full license text follows.

NOTICE
cat "$SRC/COPYING.LGPLv2.1" >> "$OUT/NOTICE.txt"

echo "built $OUT/bin/ffmpeg ($(lipo -archs "$OUT/bin/ffmpeg"))"
