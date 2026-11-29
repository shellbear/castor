#!/usr/bin/env bash
# Build the ffmpeg and ffprobe that ship inside Castor.app.
#
#   ./scripts/build-ffmpeg.sh               # this Mac's architecture
#   ./scripts/build-ffmpeg.sh --universal   # arm64 + x86_64 (release builds)
#
# Output: build/ffmpeg/bin/{ffmpeg,ffprobe} and build/ffmpeg/NOTICE.txt.
#
# The build is LGPL (no --enable-gpl, no --enable-nonfree), so the binaries can
# ship next to an MIT app; the script fails if configure reports any other
# license. It contains every native decoder and demuxer, and only the
# encoders, muxers and filters Castor's pipeline uses: VideoToolbox and
# AudioToolbox do the encoding.
#
# One library is linked in: dav1d (BSD 2-clause), the software AV1 decoder.
# ffmpeg's own AV1 decoder only works with hardware, which Macs before the M3
# do not have.
#
# Needs meson, ninja and pkg-config (brew install meson ninja pkgconf), and
# nasm for x86_64.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
URL="https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"
DAV1D_VERSION=1.5.5
DAV1D_SHA256=ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e
DAV1D_URL="https://downloads.videolan.org/pub/videolan/dav1d/$DAV1D_VERSION/dav1d-$DAV1D_VERSION.tar.xz"
DEPLOYMENT_TARGET=14.0

OUT="$PWD/build/ffmpeg"
SRC="$OUT/src/ffmpeg-$VERSION"
DAV1D_SRC="$OUT/src/dav1d-$DAV1D_VERSION"
HOST_ARCH="$(uname -m)"
ARCHS=("$HOST_ARCH")
[[ "${1:-}" == "--universal" ]] && ARCHS=(arm64 x86_64)

CONFIGURE_FLAGS=(
    --disable-autodetect
    --enable-videotoolbox --enable-audiotoolbox
    --enable-zlib --enable-bzlib --enable-iconv
    --enable-libdav1d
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

for tool in meson ninja pkg-config; do
    command -v "$tool" >/dev/null || {
        echo "error: $tool is needed to build dav1d (brew install meson ninja pkgconf)" >&2
        exit 1
    }
done

# Downloads a source archive, checks it against its pinned checksum, unpacks it.
fetch() {  # fetch <url> <sha256> <unpacked directory>
    local url="$1" sha="$2" directory="$3"
    [[ -d "$directory" ]] && return
    local archive="$OUT/src/${url##*/}"
    [[ -f "$archive" ]] || curl -fsSL "$url" -o "$archive"
    echo "$sha  $archive" | shasum -a 256 -c - >/dev/null || {
        echo "error: $archive does not match the pinned checksum" >&2
        rm -f "$archive"
        exit 1
    }
    tar -xf "$archive" -C "$OUT/src"
}

mkdir -p "$OUT/src"
fetch "$URL" "$SHA256" "$SRC"
fetch "$DAV1D_URL" "$DAV1D_SHA256" "$DAV1D_SRC"

# Everything that decides what a build contains. A build made from anything
# else is redone rather than reused.
RECIPE="ffmpeg $VERSION, dav1d $DAV1D_VERSION, macOS $DEPLOYMENT_TARGET, ${CONFIGURE_FLAGS[*]}"

# dav1d as a static library under <prefix>/dav1d, for ffmpeg to link.
build_dav1d() {  # build_dav1d <arch> <prefix>
    local arch="$1" prefix="$2" builddir="$OUT/obj-dav1d-$1"
    local family="$arch"
    [[ "$arch" == "arm64" ]] && family=aarch64
    rm -rf "$builddir"
    mkdir -p "$builddir"
    # Always described as a cross build, so both architectures are built the
    # same way whatever Mac this runs on.
    cat > "$builddir/target.ini" <<TARGET
[binaries]
c = ['clang', '-arch', '$arch']
ar = 'ar'
strip = 'strip'

[built-in options]
c_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET']
c_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET']

[host_machine]
system = 'darwin'
cpu_family = '$family'
cpu = '$family'
endian = 'little'
TARGET
    meson setup "$builddir/build" "$DAV1D_SRC" \
        --cross-file "$builddir/target.ini" \
        --prefix="$prefix/dav1d" --libdir=lib \
        --buildtype=release --default-library=static \
        -Denable_tools=false -Denable_tests=false >"$builddir/setup.log" 2>&1 \
        || { tail -30 "$builddir/setup.log" >&2; exit 1; }
    ninja -C "$builddir/build" install >"$builddir/build.log" 2>&1 \
        || { tail -30 "$builddir/build.log" >&2; exit 1; }
    rm -rf "$builddir"
}

for arch in "${ARCHS[@]}"; do
    prefix="$OUT/$arch"
    if [[ -x "$prefix/bin/ffmpeg" && -x "$prefix/bin/ffprobe" \
        && "$(cat "$prefix/recipe.txt" 2>/dev/null)" == "$RECIPE" ]]; then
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
    echo "building dav1d $DAV1D_VERSION ($arch)…"
    build_dav1d "$arch" "$prefix"
    echo "building ffmpeg $VERSION ($arch)…"
    (
        cd "$builddir"
        # Only the dav1d built above is visible: nothing from Homebrew or the
        # system can be linked by accident.
        PKG_CONFIG_LIBDIR="$prefix/dav1d/lib/pkgconfig" "$SRC/configure" \
            --prefix="$prefix" --arch="$arch" --cc="clang -arch $arch" \
            --pkg-config=pkg-config --pkg-config-flags=--static \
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
    echo "$RECIPE" > "$prefix/recipe.txt"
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

They contain dav1d (https://code.videolan.org/videolan/dav1d), version
$DAV1D_VERSION, the AV1 decoder from VideoLAN, under the BSD 2-clause license
reproduced at the end of this file.

Source code: $DAV1D_URL
SHA-256:     $DAV1D_SHA256

The full text of the GNU Lesser General Public License follows.

NOTICE
cat "$SRC/COPYING.LGPLv2.1" >> "$OUT/NOTICE.txt"
{
    printf '\n\n%s\n\n' "dav1d $DAV1D_VERSION license"
    cat "$DAV1D_SRC/COPYING"
} >> "$OUT/NOTICE.txt"

echo "built $OUT/bin/ffmpeg ($(lipo -archs "$OUT/bin/ffmpeg"))"
