# Changelog

All notable changes to Castor are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The release workflow publishes the section for the pushed tag as the GitHub
release notes, so every release needs a `## [X.Y.Z] - YYYY-MM-DD` heading here.

## [Unreleased]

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
