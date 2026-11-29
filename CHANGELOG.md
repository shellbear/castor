# Changelog

All notable changes to Castor are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The release workflow publishes the section for the pushed tag as the GitHub
release notes, so every release needs a `## [X.Y.Z] - YYYY-MM-DD` heading here.

## [Unreleased]

### Added

- **Audio track choice.** Films with several audio tracks get a picker
  ("French · 5.1 · AC3"); changing it while playing restarts at the same spot.
- **Subtitles you can switch while watching.** Every text subtitle is sent to
  the Chromecast up front, so changing or hiding subtitles is instant.
- **Subtitle files next to the video.** `Film.srt`, `Film.en.srt`,
  `Film.fr.forced.ass` and `.vtt` files are picked up automatically.
- **Volume and skip buttons.** A volume slider for Chromecast, and buttons to
  jump back 10 or ahead 30 seconds.
- **Open videos with Castor.** Finder's Open With, `open -a Castor film.mkv`,
  and dropping a file on the menu all select the video.
- **Activity log.** Commands, playback decisions and failures go to the
  system log (`log show --predicate 'subsystem == "com.shellbear.Castor"'`).

### Changed

- The Mac no longer goes to sleep while a video is playing.
- `castor cast <video> --device NAME` and `castor://cast?…&device=NAME` wait
  up to 15 seconds for the device to be found, so they work right after launch.
- Subtitle and audio tracks are named by language ("French") instead of code
  ("FRE").
- Error messages say what went wrong and what to try.
- `castor://` commands and opened files are handled by the app itself, so
  they work even if the menu has never been opened.

### Fixed

- When a video ends, is stopped from the TV, or another app takes over the TV,
  Castor now notices: the player disappears and a finished film leaves
  Continue Watching.
- A lost connection to the device is reported instead of leaving a frozen
  player behind.
- Quitting mid-film stops the TV, ffmpeg and the local server, and removes
  temporary files; leftovers from a crash are cleaned up at the next launch.
- Picking a non-default audio track on a file that could be played directly
  no longer plays the default track.

## [0.2.0] - 2026-11-29

### Added

- **Homebrew install.** `brew install shellbear/tap/castor` installs the app
  together with ffmpeg, which Castor needs to read and convert videos.
- **`castor` command.** Opens the menu bar app and drives it from a terminal:
  `castor cast <video>`, `castor toggle`, `castor stop`, `castor resume-last`.
- **Downloadable builds.** Every release ships a universal archive plus
  smaller Apple Silicon and Intel ones, with SHA-256 checksums.
- **New app icon.** A close-up beaver face, with a matching menu bar icon.

### Fixed

- The app reported its version as 1.0 instead of the real release number.

## [0.1.0] - 2026-07-06

First working version.

- AirPlay and Chromecast streaming from the macOS menu bar.
- Direct play, remux or hardware transcode (VideoToolbox), picked per file and
  device.
- Full seeking during transcodes through predicted VOD playlists.
- Embedded text subtitles converted to WebVTT and side-loaded.
- Continue Watching: progress is saved continuously, resume on any device.
- `castor://` URL scheme for automation.

[Unreleased]: https://github.com/shellbear/castor/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/shellbear/castor/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/shellbear/castor/releases/tag/v0.1.0
