import CastorEngine
import SwiftUI

struct MenuContent: View {
    @Environment(AppState.self) private var appState
    @State private var showsSettings: Bool

    init(showsSettings: Bool = false) {
        _showsSettings = State(initialValue: showsSettings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()

            if appState.playback != nil {
                NowPlayingView()
                Divider()
            }

            PlaylistView()
            audioSection
            subtitleSection

            if appState.playback == nil, !appState.continueWatching.isEmpty {
                Divider()
                continueWatchingSection
            }

            Divider()
            deviceSection

            if let error = appState.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if appState.ffmpegMissing {
                Text("ffmpeg not found. This build expects Homebrew's: `brew install ffmpeg`.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if showsSettings {
                Divider()
                settingsSection
            }
        }
        .padding(12)
        .frame(width: 330)
        .onAppear { appState.prepareSubtitlesIfNeeded() }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            appState.add(files)
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Castor").font(.headline)
            Text(appState.appVersion)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                showsSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
            .help("Quit Castor")
            .accessibilityLabel("Quit Castor")
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Continue Watching")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(appState.continueWatching) { entry in
                Button {
                    appState.resume(entry)
                } label: {
                    HStack {
                        Image(systemName: "memories")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).lineLimit(1).truncationMode(.middle)
                            ProgressView(value: entry.fractionWatched)
                                .controlSize(.small)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var audioSection: some View {
        @Bindable var appState = appState
        let tracks = appState.selectedMediaInfo?.audio ?? []
        if tracks.count > 1 {
            Picker(selection: $appState.selectedAudioIndex) {
                ForEach(tracks, id: \.index) { track in
                    Text(track.displayLabel()).tag(Int?.some(track.index))
                }
            } label: {
                Label("Audio", systemImage: "waveform")
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .disabled(appState.isConnecting)
        }
    }

    @ViewBuilder
    private var subtitleSection: some View {
        @Bindable var appState = appState
        if !appState.subtitleOptions.isEmpty {
            Picker(selection: $appState.selectedSubtitleID) {
                Text("None").tag(Int?.none)
                ForEach(appState.subtitleOptions) { option in
                    Text(option.label).tag(Int?.some(option.id))
                }
            } label: {
                Label("Subtitles", systemImage: "captions.bubble")
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .disabled(appState.isConnecting)
            if appState.subtitleOptions.first(where: { $0.id == appState.selectedSubtitleID })?.burnInStreamIndex != nil {
                Text("Picture subtitles are drawn into the video, so it is re-encoded.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var settingsSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            Toggle("Play the next video automatically", isOn: $appState.playsNextAutomatically)
            Toggle("Resume what was playing when Castor opens", isOn: $appState.resumesOnLaunch)
            Toggle("Open Castor at login", isOn: $appState.opensAtLogin)
            Toggle("Always re-encode (compatibility mode)", isOn: $appState.forceTranscode)
            HStack(spacing: 14) {
                Link("Source code", destination: Self.repository)
                Link("What's new", destination: Self.repository.appending(path: "releases"))
                Link("Report a problem", destination: Self.repository.appending(path: "issues"))
            }
            .padding(.top, 4)
        }
        .font(.caption)
        .toggleStyle(.checkbox)
    }

    private static let repository = URL(string: "https://github.com/shellbear/castor")!

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Devices")
                .font(.caption)
                .foregroundStyle(.secondary)

            if appState.devices.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Searching your network…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(appState.devices) { device in
                    Button {
                        appState.cast(to: device)
                    } label: {
                        HStack {
                            Image(systemName: "tv")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                if let model = device.model {
                                    Text(model)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.selectedFile == nil || appState.isConnecting)
                }
            }

            HStack(spacing: 8) {
                Button {
                    appState.startAirPlay()
                } label: {
                    HStack {
                        Image(systemName: "airplay.video")
                        Text("Stream via AirPlay")
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(appState.selectedFile == nil || appState.isConnecting)

                RoutePickerView(player: appState.airplay.player)
                    .frame(width: 22, height: 22)
            }

            if appState.selectedFile == nil {
                Text("Add a video to start casting.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if appState.isConnecting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(appState.connectingStatus).font(.caption)
                }
            }
        }
    }
}

/// The videos lined up to play, with the selected one marked.
struct PlaylistView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Playlist")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if appState.queue.count > 1 {
                    Button("Clear") { appState.clearQueue() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
                Button {
                    appState.openFilePicker()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .help("Add videos or a folder")
                .accessibilityLabel("Add videos")
            }

            if appState.queue.isEmpty {
                Button {
                    appState.openFilePicker()
                } label: {
                    Label("Open Video…", systemImage: "folder")
                }
                Text("Or drop videos or a folder here.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if appState.queue.count > 6 {
                ScrollView {
                    rows
                }
                .frame(height: 6 * 26)
            } else {
                rows
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(appState.queue) { item in
                PlaylistRow(item: item, isCurrent: item.url == appState.selectedFile)
            }
        }
    }
}

private struct PlaylistRow: View {
    @Environment(AppState.self) private var appState
    let item: AppState.QueueItem
    let isCurrent: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isCurrent ? "play.fill" : "film")
                .font(.caption)
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 14)
            Text(item.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .fontWeight(isCurrent ? .medium : .regular)
            Spacer(minLength: 4)
            if isHovered {
                Button {
                    appState.remove(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .help("Remove from the playlist")
                .accessibilityLabel("Remove \(item.title)")
            } else if let duration = item.duration, duration > 0 {
                Text(Timestamp.text(duration))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .onTapGesture { appState.choose(item) }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

struct NowPlayingView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        if let playback = appState.playback {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(playback.title).lineLimit(1).truncationMode(.middle)
                        Text(playback.deviceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let duration = playback.duration, duration > 0 {
                    Slider(
                        value: Binding(
                            get: { min(playback.position, duration) },
                            set: { appState.playback?.position = $0 }
                        ),
                        in: 0...duration
                    ) { editing in
                        appState.playback?.isScrubbing = editing
                        if !editing {
                            appState.seek(to: appState.playback?.position ?? 0)
                        }
                    }
                    .accessibilityLabel("Position")
                    HStack {
                        Text(Timestamp.text(playback.position))
                        Spacer()
                        Text(Timestamp.text(duration))
                    }
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 14) {
                    if appState.previousInQueue != nil {
                        control("backward.end.fill", "Previous video") { appState.playPrevious() }
                    }
                    control("gobackward.10", "Back 10 seconds") { appState.skip(by: -10) }
                    Button {
                        appState.togglePlayPause()
                    } label: {
                        Image(systemName: playback.state == .playing ? "pause.fill" : "play.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .help(playback.state == .playing ? "Pause" : "Play")
                    .accessibilityLabel(playback.state == .playing ? "Pause" : "Play")
                    control("goforward.30", "Forward 30 seconds") { appState.skip(by: 30) }
                    if appState.nextInQueue != nil {
                        control("forward.end.fill", "Next video") { appState.playNext() }
                    }
                    control("stop.fill", "Stop") { appState.stopPlayback() }

                    Spacer()

                    if playback.state == .buffering {
                        ProgressView().controlSize(.small)
                    }
                }

                if let volume = playback.volume {
                    HStack(spacing: 6) {
                        Image(systemName: "speaker.fill")
                        Slider(
                            value: Binding(
                                get: { volume },
                                set: { appState.playback?.volume = $0 }
                            ),
                            in: 0...1
                        ) { editing in
                            appState.playback?.isAdjustingVolume = editing
                            if !editing, let level = appState.playback?.volume {
                                appState.setVolume(level)
                            }
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Volume")
                        Image(systemName: "speaker.wave.3.fill")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

enum Timestamp {
    /// "1:23:45" or "4:05".
    static func text(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
