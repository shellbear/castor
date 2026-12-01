# Changelog

All notable changes to Castor are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The release workflow publishes the section for the pushed tag as the GitHub
release notes, so every release needs a `## [X.Y.Z] - YYYY-MM-DD` heading here.

## [Unreleased]

### Fixed

- **Slow conversions no longer look broken.** When a piece of the video took
  more than 15 seconds to convert (a slow Mac, a heavy file), the device was
  told there was an error, although Castor was still working on it. It now
  gets the piece when it is ready, up to 30 seconds.
- After a seek, requests the device had already made for the old position
  are answered at once instead of being held until they time out.
- **Castor no longer freezes while it reads a video.** On Macs with few
  cores, looking at a file or extracting its subtitles could stall
  everything else, playback on the device included, until that finished.

## [0.2.1] - 2026-11-30

### Added

- **Castor remembers the playlist.** The queue and the selected video are
  back at the next launch.
- **Castor remembers your tracks.** The audio and subtitle tracks picked for
  a video are used again the next time it plays.
- **Resume when Castor opens**, a setting behind the gear button: what was on
  a device when Castor quit (or the Mac restarted) starts again at the same
  spot. Off by default.
- **Change audio language instantly over AirPlay.** Every audio track is now
  sent alongside the video, so switching no longer restarts it. Chromecast
  still restarts at the same position.
- **HDR films on devices without HDR.** When an HDR film (HDR10 or HLG) has
  to become H.264 for a device that cannot take HEVC, its brightness and
  colours are now converted for an ordinary screen. Before, they were sent
  as they were and looked grey and washed out. The conversion runs on the
  GPU and costs no measurable time.
- **AV1 on every Mac.** Castor's ffmpeg now includes the dav1d decoder, so AV1
  files convert on Macs without an AV1 chip (before the M3). Macs with one
  keep using it.
- Links to the source code, the release notes and the issue tracker, in the
  settings behind the gear button.

### Changed

- Castor's own behaviour (playlist, what comes back at launch, remembered
  tracks, resuming) now has automated tests, run on every change alongside
  the engine's.
- Continue Watching for a video last played over AirPlay now loads it, ready
  for the Apple TV to be picked.
- Opening several videos at once selects the first of them, whatever was
  selected before.

### Fixed

- **Sound out of step after seeking.** When a video was being converted and
  its audio was not, jumping ahead could leave the sound several seconds
  behind the picture. Every seek now lands picture and sound on the same
  clock.
- A seek that arrived while the previous one was still starting could restart
  the conversion twice.
- A device asking for the stream's header in the instant ffmpeg was writing
  it could be handed half of it.

## [0.2.0] - 2026-11-29

### Added

- **Homebrew install.** `brew install shellbear/tap/castor` installs the app
  and a `castor` command. Nothing else is needed: Castor now carries its own
  ffmpeg.
- **Downloadable builds.** Every release ships a universal archive plus
  smaller Apple Silicon and Intel ones, with SHA-256 checksums.
- **Playlist.** Queue several videos or a whole folder; each shows its length,
  and the next one starts by itself on the same device. Previous and next
  buttons join the player.
- **Subtitles over AirPlay.** Subtitles now reach Apple TVs too, and can be
  changed while watching.
- **Blu-ray and DVD subtitles.** Picture-based tracks (PGS, VobSub) are listed
  and, when chosen, drawn into the video.
- **Subtitle files next to the video.** `Film.srt`, `Film.en.srt`,
  `Film.fr.forced.ass` and `.vtt` files are picked up automatically.
- **Subtitles you can switch while watching.** Every text subtitle is sent to
  the device up front, so changing or hiding subtitles is instant.
- **Audio track choice.** Films with several audio tracks get a picker
  ("French · 5.1 · AC3"); changing it while playing restarts at the same spot.
- **Media keys.** The keyboard's play/pause and skip keys, headphone buttons
  and Control Center control what plays on the TV.
- **Volume and skip buttons.** A volume slider for Chromecast, and buttons to
  jump back 10 or ahead 30 seconds.
- **Open at login**, in the settings behind the gear button.
- **`castor` command.** Opens the menu bar app and drives it from a terminal:
  `castor cast <video>`, `castor toggle`, `castor stop`, `castor resume-last`.
- **Open videos with Castor.** Finder's Open With, `open -a Castor film.mkv`,
  and dropping files or folders on the menu all add to the playlist.
- **Activity log.** Commands, playback decisions and failures go to the
  system log (`log show --predicate 'subsystem == "com.shellbear.Castor"'`).
- **New app icon.** A close-up beaver face, with a matching menu bar icon.

### Changed

- **Conversions stay on the GPU.** When a video has to be re-encoded, frames
  go from VideoToolbox's decoder through its scaler to its encoder without
  being copied to main memory: the same speed for about a fifth of the CPU
  time and half the memory. Sources VideoToolbox cannot decode fall back to
  software decoding automatically.
- **Better picture when converting.** Devices that decode HEVC get 10-bit
  HEVC when the source is 10-bit, so bit depth and HDR survive; 4K sources
  stay 4K for them.
- **Better sound when converting.** Audio is encoded with Apple's AAC
  encoder, with more bitrate for surround tracks.
- The Mac no longer goes to sleep while a video is playing.
- `castor cast <video> --device NAME` and `castor://cast?…&device=NAME` wait
  up to 15 seconds for the device to be found, so they work right after launch.
- Subtitle and audio tracks are named by language ("French") instead of code
  ("FRE").
- Error messages say what went wrong and what to try.
- `castor://` commands and opened files are handled by the app itself, so
  they work even if the menu has never been opened.

### Fixed

- A 4K file sent to a 1080p Chromecast is now scaled down instead of failing
  to play.
- When a video ends, is stopped from the TV, or another app takes over the TV,
  Castor now notices: the player disappears and a finished film leaves
  Continue Watching.
- A lost connection to the device is reported instead of leaving a frozen
  player behind.
- Quitting mid-film stops the TV, ffmpeg and the local server, and removes
  temporary files; leftovers from a crash are cleaned up at the next launch.
- Picking a non-default audio track on a file that could be played directly
  no longer plays the default track.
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

[Unreleased]: https://github.com/shellbear/castor/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/shellbear/castor/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/shellbear/castor/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/shellbear/castor/releases/tag/v0.1.0
