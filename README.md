<h1 align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Castor app icon: a close-up beaver face with two big front teeth"><br>
  Castor
</h1>

**Stream any video from your Mac to Apple TV, Chromecast, and Smart TVs — native, fast, open source.**

Castor lives in your menu bar. Pick a video, pick a device, and it plays on
your TV at the highest quality the device can decode — bit-exact original
streams whenever possible, Apple Silicon hardware encoding when conversion is
unavoidable.

[![Latest release](https://img.shields.io/github/v/release/shellbear/castor?sort=semver&color=blue)](https://github.com/shellbear/castor/releases/latest)
[![CI](https://github.com/shellbear/castor/actions/workflows/ci.yml/badge.svg)](https://github.com/shellbear/castor/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](https://github.com/shellbear/castor/releases/latest)
[![License: MIT](https://img.shields.io/github/license/shellbear/castor?color=informational)](LICENSE)

> ⚠️ **Early development.** The core works; edges are rough. Issues and PRs
> welcome.

## Install

### Homebrew

```bash
brew install shellbear/tap/castor
castor            # opens Castor in the menu bar
```

This also installs [ffmpeg](https://ffmpeg.org), which Castor uses to read and
convert videos.

### Download a build

Latest release — a universal build, or a smaller per-arch slice:

| Mac | Download |
|---|---|
| Apple Silicon | [`castor-arm64.tar.gz`](https://github.com/shellbear/castor/releases/latest/download/castor-arm64.tar.gz) |
| Intel | [`castor-x86_64.tar.gz`](https://github.com/shellbear/castor/releases/latest/download/castor-x86_64.tar.gz) |
| Universal | [`castor-universal.tar.gz`](https://github.com/shellbear/castor/releases/latest/download/castor-universal.tar.gz) |

The builds are ad-hoc signed, so clear the quarantine flag on first run:

```bash
tar -xzf castor-*.tar.gz                           # → castor + Castor.app (keep them together)
xattr -dr com.apple.quarantine castor Castor.app   # ad-hoc signed → clear Gatekeeper
brew install ffmpeg                                # Castor looks for Homebrew's ffmpeg
```

Every release ships SHA-256 checksums; see the
[releases page](https://github.com/shellbear/castor/releases) for all versions.

### From source

See [Building](#building); `make install` puts `castor` and `Castor.app` into
your Homebrew prefix (or `/usr/local`).

## Features

- 📺 **AirPlay & Chromecast** — Google Cast protocol implemented natively in
  Swift; AirPlay through AVKit external playback
- 🎯 **Quality first** — a decision engine picks the cheapest path:
  *direct play* (serve original bytes) → *remux* (repackage, no re-encode) →
  *transcode* (VideoToolbox hardware encoder, last resort)
- ⚡ **Fast** — remuxing runs at hundreds of times realtime; a full movie is
  ready to seek in seconds. Transcodes run on the media engine at a few
  percent CPU
- 🔍 **Full seeking, even mid-transcode** — a predicted VOD playlist plus
  keyframe-aligned encoder restarts means the seek bar always spans the whole
  film
- 💬 **Subtitles** — embedded text tracks (SRT/ASS) and subtitle files next to
  the video, converted to WebVTT and side-loaded; switch them while watching.
  Forced tracks are enabled automatically to match the audio language
- 🔊 **Audio tracks** — pick the language; only that track is sent
- ⏯️ **Resumable** — progress is saved continuously; quit mid-movie and pick
  up where you left off, on any device
- 😴 **Stays out of the way** — keeps the Mac awake only while a video plays,
  and cleans up after itself when the film ends or you quit
- 🔗 **Scriptable** — a `castor` command and a `castor://` URL scheme (`cast`,
  `toggle`, `stop`, `resume-last`) for Raycast, Shortcuts, or shell scripts

## How it works

Casting protocols don't push video — they hand the TV a URL and the TV pulls.
Castor runs a local HTTP server and tells each device to fetch from it:

```
 file ──► ffprobe ──► planner ──┬──► direct play (Range requests, bit-exact)
                                ├──► remux-ahead (-c copy → fMP4 HLS, ~500× realtime)
                                └──► transcode  (VideoToolbox H.264, seekable VOD HLS)
                                          │
                              local HTTP server (CORS + Range)
                                          │
                     ┌────────────────────┼────────────────────┐
                 Chromecast          Apple TV               Smart TV
              (CASTv2 protocol)  (AVPlayer external      (DLNA — roadmap)
                                     playback)
```

Measured on an M3 Pro with a 1080p 10-bit HEVC BluRay rip (82 min):

| Path | Speed | CPU |
|---|---|---|
| Remux to fMP4 HLS (`-c copy`) | **517× realtime** — whole movie in 9.5 s | ~1 s total CPU |
| HEVC 10-bit → H.264 12 Mbps (VideoToolbox) | **8.5× realtime** | ~10 % |

Because compatible files are never re-encoded, what your TV decodes is the
same bitstream a Blu-ray player would send over HDMI. When transcoding is
required, color metadata is preserved and bitrate is spent generously — the
LAN doesn't care.

## Requirements

- macOS 14+
- [ffmpeg](https://ffmpeg.org): the Homebrew formula installs it for you;
  otherwise `brew install ffmpeg` (bundled, signed binaries are on the roadmap)

## From the terminal

The `castor` command opens the app and forwards commands to it:

```bash
castor                                         # open Castor in the menu bar
castor cast ~/Movies/film.mkv                  # pick a video
castor cast film.mkv --device "Living Room TV" # ...and cast it there once the device is found
castor toggle                                  # play or pause
castor stop
castor resume-last                             # resume the last unfinished video
```

The same commands exist as URLs (`castor://toggle`,
`castor://cast?path=/path/to/film.mkv&device=Living%20Room%20TV`) for
Shortcuts and Raycast. Videos can also be opened with Castor from Finder
(Open With) or dropped on its menu.

If something misbehaves, Castor's activity log helps:

```bash
log show --last 10m --info --predicate 'subsystem == "com.shellbear.Castor"'
```

## Building

```sh
brew install xcodegen ffmpeg
git clone https://github.com/shellbear/castor && cd castor
make build   # generates Castor.xcodeproj, builds the app
make run
```

`make install` builds the release app and installs `castor` + `Castor.app`
into your Homebrew prefix (`make install PREFIX=~/.local` installs elsewhere);
`make app` just builds them into `build/release/`.

`make test` runs the engine test suite (protocol codec, planner matrix, HTTP
range serving, HLS session integration).

On first cast, macOS will ask for **Local Network** permission — Castor needs
it to discover devices and serve them media.

## Architecture

The repo is a thin SwiftUI app over a UI-free Swift package:

```
App/                      menu bar UI (SwiftUI MenuBarExtra)
Packages/CastorEngine/
  Discovery/              Bonjour browsing (_googlecast._tcp)
  Probe/                  ffprobe wrapper → MediaInfo
  Planner/                direct play / remux / transcode decisions
  Streamer/               ffmpeg sessions, HLS playlists, seek-restart
  Server/                 HTTP server: Range, CORS, HLS routes
  Cast/                   CASTv2: protobuf codec, TLS channel, media controller
  AirPlay/                AVPlayer external playback
  History/                resume positions (JSON)
  Subtitles/              text tracks → WebVTT
```

Everything protocol-shaped is unit-tested; `CastorEngine` never imports UI
frameworks.

## Releasing

`MARKETING_VERSION` in `project.yml` is the single source of truth for the
version, and `CHANGELOG.md` for the release notes. To release: bump the
version, rename `[Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`, commit, then run
`make release`. It tags and pushes, waits for the Release workflow to publish
the universal and per-arch archives, then points the Homebrew tap
(`shellbear/tap/castor`) at them. CI cannot push to the tap, so that last step
runs with your own git credentials; `./scripts/update-tap.sh --dry-run` shows
the formula change first.

## Roadmap

Before 1.0:

- Subtitles over AirPlay (today they reach Chromecast only)
- Bitmap subtitle burn-in (PGS/VobSub), the usual Blu-ray subtitle format
- Launch at login, and media keys that control the TV
- Notarized builds with bundled LGPL ffmpeg: no Homebrew dependency, no
  quarantine step

Later:

- DLNA/UPnP for Smart TVs without Cast or AirPlay
- HDR passthrough & tone mapping, styled-ASS fidelity
- Multi-audio HLS renditions (switch language without restarting)
- Raycast extension on top of the `castor://` scheme
- Sparkle auto-updates

## Why "Castor"?

*Castor* is French for **beaver** — an industrious builder who lives in
streams. It's also a star in Gemini and happens to contain "cast". The name
was too good to pass up.

## License

[MIT](LICENSE)
