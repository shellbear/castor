import AppKit
import CastorEngine
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppState {
    struct Playback {
        var deviceName: String
        var title: String
        var state: CastClient.PlaybackSnapshot.State = .buffering
        var position: Double = 0
        var duration: Double?
        var isScrubbing = false
        /// 0…1 when the device reports a volume Castor can set (Chromecast).
        var volume: Double?
        var isAdjustingVolume = false
    }

    private enum Backend {
        case chromecast(CastClient, CastDevice)
        case airplay
    }

    /// A cast asked for by name before discovery has found that device.
    private struct PendingCast {
        var deviceName: String
        var id = UUID()
        /// Say so if the device never shows up (explicit commands do; a
        /// resume that merely remembers its last device does not).
        var reportsFailure: Bool
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.shellbear.Castor", category: "app")

    let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let airplay = AirPlayController()

    private(set) var devices: [CastDevice] = []
    private(set) var selectedFile: URL?
    private(set) var selectedMediaInfo: CastorEngine.MediaInfo?
    private(set) var subtitleOptions: [SubtitleOption] = []
    private(set) var isConnecting = false
    /// What the "connecting" wait is currently spent on.
    private(set) var connectingStatus = "Connecting…"
    private(set) var continueWatching: [HistoryEntry] = []
    var playback: Playback?
    var errorMessage: String?
    var ffmpegMissing = false

    /// The subtitle to show, by `SubtitleOption.id`; nil for none.
    var selectedSubtitleID: Int? {
        didSet {
            if selectedSubtitleID != oldValue { subtitleSelectionChanged() }
        }
    }

    /// The audio track to play, by stream index.
    var selectedAudioIndex: Int? {
        didSet {
            if selectedAudioIndex != oldValue { audioSelectionChanged() }
        }
    }

    var forceTranscode: Bool = UserDefaults.standard.bool(forKey: "forceTranscode") {
        didSet { UserDefaults.standard.set(forceTranscode, forKey: "forceTranscode") }
    }

    private let server = StreamServer()
    private let history = HistoryStore()
    private var serverStarted = false
    private var discoveryTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var backend: Backend?
    private var hlsSession: HLSSession?
    private var activeFile: URL?
    private var activeAudioIndex: Int?
    private var activeBurnInIndex: Int?
    private var loadedSubtitleIDs: Set<Int> = []
    private var lastSavedPosition: Double = .infinity
    private var pendingCast: PendingCast?
    private var sleepActivity: (any NSObjectProtocol)?

    /// Converted subtitles for the selected file: nil until conversion ends.
    private var preparedSubtitles: [Int: URL]?
    private var subtitleDirectory: URL?
    private var subtitleTask: Task<Void, Never>?
    /// The folder the playing session's subtitles are served from.
    private var activeSubtitleDirectory: URL?

    init() {
        let swept = TemporaryFiles.sweepStale()
        if swept > 0 {
            Self.log.info("Removed \(swept) leftover folder(s) from an earlier run")
        }
        discoveryTask = Task { [weak self] in
            for await list in CastDiscovery.devices() {
                self?.devices = list
                self?.resolvePendingCast()
            }
        }
        Task { await refreshHistory() }
    }

    // MARK: - File selection

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.videoTypes
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            selectFile(url)
        }
    }

    static let videoTypes: [UTType] = {
        var types: [UTType] = [.movie, .mpeg4Movie, .quickTimeMovie, .avi]
        for fileExtension in ["mkv", "webm", "ts", "m2ts"] {
            if let type = UTType(filenameExtension: fileExtension) { types.append(type) }
        }
        return types
    }()

    func selectFile(_ url: URL) {
        selectedFile = url
        selectedMediaInfo = nil
        subtitleOptions = []
        selectedSubtitleID = nil
        selectedAudioIndex = nil
        errorMessage = nil
        discardPreparedSubtitles()
        probeTask?.cancel()
        probeTask = Task { await probeSelection(url) }
    }

    private func probeSelection(_ url: URL) async {
        guard let tools = FFTools.locate() else {
            ffmpegMissing = true
            return
        }
        ffmpegMissing = false
        let info: CastorEngine.MediaInfo
        do {
            info = try await MediaProber(tools: tools).probe(url)
        } catch {
            if selectedFile == url {
                errorMessage = "Castor could not read this file: \(error.localizedDescription)"
            }
            return
        }
        guard selectedFile == url, !Task.isCancelled else { return }

        selectedMediaInfo = info
        let audio = Planner.selectAudio(from: info, preferred: nil)
        selectedAudioIndex = audio?.index
        let options = SubtitleCatalog.options(
            for: info,
            siblingFileNames: SubtitleCatalog.siblingFileNames(of: url)
        )
        subtitleOptions = options
        selectedSubtitleID = SubtitleCatalog.defaultOption(in: options, audioLanguage: audio?.language)?.id
        prepareSubtitles(options, for: info, tools: tools)
    }

    /// Converts every subtitle to WebVTT in the background, so they are ready
    /// (and switchable) by the time a device is picked.
    private func prepareSubtitles(_ options: [SubtitleOption], for info: CastorEngine.MediaInfo, tools: FFTools) {
        guard !options.isEmpty else {
            preparedSubtitles = [:]
            return
        }
        let directory = TemporaryFiles.newSubtitlesDirectory()
        subtitleDirectory = directory
        subtitleTask = Task { [weak self] in
            let files = await SubtitleExtractor(tools: tools).prepare(options, from: info, into: directory)
            guard let self, self.subtitleDirectory == directory else { return }
            self.preparedSubtitles = files
            Self.log.info("Prepared \(files.count) of \(options.count) subtitle(s)")
        }
    }

    private func discardPreparedSubtitles() {
        subtitleTask?.cancel()
        subtitleTask = nil
        preparedSubtitles = nil
        // A playing session may still serve these files; then they go when
        // it ends.
        if let subtitleDirectory, subtitleDirectory != activeSubtitleDirectory {
            try? FileManager.default.removeItem(at: subtitleDirectory)
        }
        subtitleDirectory = nil
    }

    /// The converted subtitles. Waits for the conversion when a subtitle is
    /// wanted; otherwise only briefly, so a slow disk never delays the film.
    private func subtitlesForCasting(wanted: Bool) async -> [Int: URL] {
        let deadline = ContinuousClock.now + .seconds(wanted ? 120 : 3)
        if preparedSubtitles == nil, wanted {
            connectingStatus = "Preparing subtitles…"
        }
        while preparedSubtitles == nil, subtitleTask != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        connectingStatus = "Connecting…"
        return preparedSubtitles ?? [:]
    }

    // MARK: - History

    func resume(_ entry: HistoryEntry) {
        let url = URL(fileURLWithPath: entry.path)
        guard FileManager.default.fileExists(atPath: entry.path) else {
            errorMessage = "File no longer exists: \(entry.title)"
            Task {
                await history.remove(path: entry.path)
                await refreshHistory()
            }
            return
        }
        selectFile(url)
        if let deviceName = entry.deviceName, !deviceName.hasPrefix("AirPlay") {
            cast(toDeviceNamed: deviceName, reportsFailure: false)
        }
    }

    private func refreshHistory() async {
        continueWatching = Array(await history.all().filter(\.isResumable).prefix(4))
    }

    private func persistProgress(position: Double) {
        guard let activeFile, let playback,
              abs(position - lastSavedPosition) >= 5
        else { return }
        lastSavedPosition = position
        let title = playback.title
        let duration = playback.duration ?? 0
        let deviceName = playback.deviceName
        Task {
            await history.update(
                path: activeFile.path,
                title: title,
                position: position,
                duration: duration,
                deviceName: deviceName
            )
            await refreshHistory()
        }
    }

    // MARK: - Commands (castor:// URLs, opened files)

    func handle(url: URL) {
        guard let command = CastorCommand(url: url) else {
            Self.log.error("Ignored a URL Castor does not understand")
            return
        }
        switch command {
        case .cast(let file, let device):
            Self.log.info("Command: cast (device given: \(device != nil))")
            guard FileManager.default.fileExists(atPath: file.path) else {
                errorMessage = "File not found: \(file.lastPathComponent)"
                return
            }
            selectFile(file)
            if let device {
                cast(toDeviceNamed: device, reportsFailure: true)
            }
        case .toggle:
            Self.log.info("Command: toggle")
            togglePlayPause()
        case .stop:
            Self.log.info("Command: stop")
            stopPlayback()
        case .resumeLast:
            Self.log.info("Command: resume-last")
            Task {
                guard let entry = await history.all().first(where: \.isResumable) else { return }
                resume(entry)
            }
        }
    }

    /// Casts to a device by name or id, waiting a little for discovery to
    /// find it: commands often arrive right after launch.
    private func cast(toDeviceNamed name: String, reportsFailure: Bool) {
        if let device = device(named: name) {
            pendingCast = nil
            cast(to: device)
            return
        }
        let pending = PendingCast(deviceName: name, reportsFailure: reportsFailure)
        pendingCast = pending
        Task {
            try? await Task.sleep(for: .seconds(15))
            guard pendingCast?.id == pending.id else { return }
            pendingCast = nil
            if pending.reportsFailure {
                errorMessage = "No device named “\(name)” was found on this network."
            }
        }
    }

    private func resolvePendingCast() {
        guard let pending = pendingCast, let device = device(named: pending.deviceName) else { return }
        pendingCast = nil
        cast(to: device)
    }

    private func device(named name: String) -> CastDevice? {
        let wanted = name.lowercased()
        return devices.first { $0.name.lowercased() == wanted || $0.id.lowercased() == wanted }
    }

    // MARK: - Session setup

    func cast(to device: CastDevice) {
        guard let file = selectedFile, !isConnecting else { return }
        Task { await startCast(file: file, device: device, startAt: nil) }
    }

    func startAirPlay() {
        guard let file = selectedFile, !isConnecting else { return }
        Task { await startAirPlaySession(file: file, startAt: nil) }
    }

    /// Probes the file, decides direct-play vs conversion, and returns the
    /// URL + content type a receiver should load.
    private func prepareMedia(
        file: URL,
        capabilities: DeviceCapabilities,
        tools: FFTools,
        renditions: [HLSSubtitleRendition] = []
    ) async throws -> (url: URL, contentType: String, info: CastorEngine.MediaInfo, plan: PlayPlan) {
        if !serverStarted {
            try await server.start()
            serverStarted = true
        }

        // A cast asked for right after picking a file waits for its probe, so
        // the default audio and subtitle choices are in place.
        if selectedFile == file {
            await probeTask?.value
        }
        let info: CastorEngine.MediaInfo
        if let selectedMediaInfo, selectedMediaInfo.url == file {
            info = selectedMediaInfo
        } else {
            info = try await MediaProber(tools: tools).probe(file)
        }
        let plan = try Planner.plan(
            media: info,
            device: capabilities,
            options: .init(
                forceTranscode: forceTranscode,
                preferredAudioStreamIndex: selectedFile == file ? selectedAudioIndex : nil,
                // Subtitles inside the stream need a stream to be inside of.
                forceHLS: !renditions.isEmpty,
                burnInSubtitleStreamIndex: selectedFile == file ? selectedBurnInIndex : nil
            )
        )
        Self.log.info("Plan: \(plan.summary, privacy: .public)")

        await stopSession()

        if plan.isDirectPlay {
            let url = try await server.share(file)
            return (url, MIMEType.forPathExtension(file.pathExtension), info, plan)
        }
        let session = try HLSSession(media: info, plan: plan, tools: tools, subtitles: renditions)
        try await session.start()
        let url = try await server.register(session)
        hlsSession = session
        return (url, "application/vnd.apple.mpegurl", info, plan)
    }

    private func resumePosition(for file: URL) async -> Double {
        guard let entry = await history.entry(forPath: file.path), entry.isResumable else {
            return 0
        }
        return entry.position
    }

    /// - Parameter startAt: where to start; nil resumes from history.
    private func startCast(file: URL, device: CastDevice, startAt: Double?) async {
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }

        guard let tools = FFTools.locate() else {
            ffmpegMissing = true
            return
        }
        ffmpegMissing = false

        do {
            let media = try await prepareMedia(file: file, capabilities: device.capabilities, tools: tools)

            // Side-load every converted subtitle, so switching needs no reload.
            var subtitleTracks: [CastClient.SubtitleTrack] = []
            var activeSubtitleID: Int?
            if selectedFile == file, !subtitleOptions.isEmpty {
                let files = await subtitlesForCasting(wanted: selectedSubtitleID != nil)
                for option in subtitleOptions {
                    guard let vtt = files[option.id], let url = try? await server.share(vtt) else { continue }
                    subtitleTracks.append(.init(id: option.id, url: url, name: option.label, language: option.language))
                }
                activeSubtitleID = subtitleTracks.contains { $0.id == selectedSubtitleID } ? selectedSubtitleID : nil
            }

            let client = CastClient(device: device)
            try await client.connect()

            let title = file.deletingPathExtension().lastPathComponent
            let startTime: Double
            if let startAt {
                startTime = startAt
            } else {
                startTime = await resumePosition(for: file)
            }
            try await client.load(
                url: media.url,
                contentType: media.contentType,
                title: title,
                duration: media.info.durationSeconds,
                startTime: startTime,
                subtitles: subtitleTracks,
                activeSubtitleId: activeSubtitleID
            )

            backend = .chromecast(client, device)
            activeFile = file
            activeAudioIndex = media.plan.audioStreamIndex
            activeBurnInIndex = media.plan.burnInSubtitleStreamIndex
            loadedSubtitleIDs = Set(subtitleTracks.map(\.id))
            activeSubtitleDirectory = subtitleTracks.isEmpty ? nil : subtitleDirectory
            lastSavedPosition = .infinity
            playback = Playback(
                deviceName: device.name,
                title: title,
                position: startTime,
                duration: media.info.durationSeconds,
                volume: try? await client.volume()
            )
            updateSleepPrevention()
            startCastStatusUpdates(for: client)
            Self.log.info("Casting started with \(subtitleTracks.count) subtitle track(s)")
        } catch {
            Self.log.error("Cast failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = "Cast failed: \(error.localizedDescription)"
            await cleanUpAfterFailedStart()
        }
    }

    private func startAirPlaySession(file: URL, startAt: Double?) async {
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }

        guard let tools = FFTools.locate() else {
            ffmpegMissing = true
            return
        }
        ffmpegMissing = false

        do {
            // AirPlay only shows subtitles that are part of the stream, so
            // every converted one goes in as a rendition.
            var renditions: [HLSSubtitleRendition] = []
            if selectedFile == file {
                await probeTask?.value
                if !subtitleOptions.isEmpty {
                    let files = await subtitlesForCasting(wanted: selectedSubtitleID != nil)
                    renditions = subtitleOptions.compactMap { option in
                        files[option.id].map {
                            HLSSubtitleRendition(
                                id: option.id,
                                name: option.label,
                                language: option.language,
                                isForced: option.isForced,
                                file: $0
                            )
                        }
                    }
                }
            }
            let media = try await prepareMedia(
                file: file,
                capabilities: .appleTV,
                tools: tools,
                renditions: renditions
            )
            let startTime: Double
            if let startAt {
                startTime = startAt
            } else {
                startTime = await resumePosition(for: file)
            }
            airplay.load(
                url: media.url,
                startTime: startTime,
                subtitleName: renditions.first { $0.id == selectedSubtitleID }?.name
            )
            backend = .airplay
            activeFile = file
            activeAudioIndex = media.plan.audioStreamIndex
            activeBurnInIndex = media.plan.burnInSubtitleStreamIndex
            loadedSubtitleIDs = Set(renditions.map(\.id))
            activeSubtitleDirectory = renditions.isEmpty ? nil : subtitleDirectory
            lastSavedPosition = .infinity
            let title = file.deletingPathExtension().lastPathComponent
            playback = Playback(
                deviceName: "AirPlay",
                title: title,
                state: .paused,
                position: startTime,
                duration: media.info.durationSeconds
            )
            updateSleepPrevention()
            startAirPlayStatusUpdates()
            Self.log.info("AirPlay session started")
        } catch {
            Self.log.error("AirPlay failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = "AirPlay failed: \(error.localizedDescription)"
            await cleanUpAfterFailedStart()
        }
    }

    /// Drops what a failed start left behind (a conversion, shared files). If
    /// it failed before replacing the session that was playing, that one
    /// carries on untouched.
    private func cleanUpAfterFailedStart() async {
        if playback == nil {
            await stopSession()
        }
    }

    /// Restarts the current video where it is, to apply a choice that cannot
    /// be changed on the fly (audio track, a subtitle that was not loaded).
    private func reloadPlayback() {
        guard let file = activeFile, let playback, let backend, !isConnecting else { return }
        let position = playback.position
        switch backend {
        case .chromecast(_, let device):
            Task { await startCast(file: file, device: device, startAt: position) }
        case .airplay:
            Task { await startAirPlaySession(file: file, startAt: position) }
        }
    }

    // MARK: - Track choices

    private var isPlayingSelectedFile: Bool {
        playback != nil && activeFile != nil && activeFile == selectedFile
    }

    private func audioSelectionChanged() {
        guard isPlayingSelectedFile, selectedAudioIndex != nil, selectedAudioIndex != activeAudioIndex else { return }
        reloadPlayback()
    }

    /// The picture subtitle track the current choice wants drawn into the video.
    private var selectedBurnInIndex: Int? {
        subtitleOptions.first { $0.id == selectedSubtitleID }?.burnInStreamIndex
    }

    private func subtitleSelectionChanged() {
        guard isPlayingSelectedFile, let backend else { return }
        if selectedBurnInIndex != activeBurnInIndex {
            // Burned-in subtitles are part of the picture: turning them on,
            // off, or changing them means encoding the video again.
            reloadPlayback()
            return
        }
        if selectedBurnInIndex != nil {
            return
        }
        if let id = selectedSubtitleID, !loadedSubtitleIDs.contains(id) {
            // Converted after the video was loaded: load again with it.
            reloadPlayback()
            return
        }
        switch backend {
        case .chromecast(let client, _):
            let id = selectedSubtitleID
            Task { try? await client.setActiveSubtitle(id) }
        case .airplay:
            airplay.selectSubtitle(named: subtitleOptions.first { $0.id == selectedSubtitleID }?.label)
        }
    }

    // MARK: - Status updates

    private func startCastStatusUpdates(for client: CastClient) {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            let pushTask = Task { [weak self] in
                for await event in await client.events() {
                    self?.handle(event, from: client)
                }
                // The stream only ends when the connection does.
                self?.connectionLost(to: client)
            }
            defer { pushTask.cancel() }
            var failures = 0
            while !Task.isCancelled {
                do {
                    if let snapshot = try await client.status() {
                        self?.apply(snapshot, from: client)
                    }
                    failures = 0
                } catch {
                    failures += 1
                    if failures >= 3 {
                        self?.connectionLost(to: client)
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func startAirPlayStatusUpdates() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let snapshot = self.airplay.snapshot
                if snapshot.didEnd {
                    self.playbackEnded(finished: true, message: nil)
                    return
                }
                if var playback = self.playback, !playback.isScrubbing {
                    playback.state = snapshot.isPlaying ? .playing : .paused
                    playback.position = snapshot.position
                    playback.deviceName = snapshot.isExternal ? "AirPlay device" : "AirPlay — pick a device"
                    self.playback = playback
                    self.updateSleepPrevention()
                    if snapshot.isPlaying {
                        self.persistProgress(position: snapshot.position)
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func isCurrent(_ client: CastClient) -> Bool {
        if case .chromecast(let current, _) = backend { return current === client }
        return false
    }

    private func handle(_ event: CastClient.Event, from client: CastClient) {
        guard isCurrent(client) else { return }
        switch event {
        case .playback(let snapshot):
            apply(snapshot, from: client)
        case .volume(let level, _):
            if playback?.isAdjustingVolume == false {
                playback?.volume = level
            }
        case .receiverStopped:
            Self.log.info("The device closed its player")
            playbackEnded(finished: false, message: nil)
        }
    }

    private func apply(_ snapshot: CastClient.PlaybackSnapshot, from client: CastClient) {
        guard isCurrent(client) else { return }

        if snapshot.state == .idle, let reason = snapshot.idleReason {
            Self.log.info("Playback ended on the device: \(reason.rawValue, privacy: .public)")
            switch reason {
            case .finished:
                playbackEnded(finished: true, message: nil)
            case .error:
                playbackEnded(
                    finished: false,
                    message: "The device could not play this video. Turning on compatibility mode may help."
                )
            case .cancelled, .interrupted:
                playbackEnded(finished: false, message: nil)
            }
            return
        }

        guard var playback, !playback.isScrubbing else { return }
        playback.state = snapshot.state
        playback.position = snapshot.position
        if let duration = snapshot.duration {
            playback.duration = duration
        }
        self.playback = playback
        updateSleepPrevention()
        if snapshot.state == .playing {
            persistProgress(position: snapshot.position)
        }
    }

    private func connectionLost(to client: CastClient) {
        guard isCurrent(client), let name = playback?.deviceName else { return }
        Self.log.error("Lost the connection to the device")
        playbackEnded(finished: false, message: "Lost the connection to \(name).")
    }

    /// The device stopped on its own: tidy up without telling it to stop.
    private func playbackEnded(finished: Bool, message: String?) {
        guard playback != nil else { return }
        if let message {
            errorMessage = message
        }
        Task { await stopSession(notifyDevice: false, finished: finished) }
    }

    // MARK: - Staying awake

    /// A sleeping Mac stops serving the video, so keep it awake while one
    /// is playing. Paused sessions let the Mac sleep as usual.
    private func updateSleepPrevention() {
        let shouldStayAwake = playback.map { $0.state == .playing || $0.state == .buffering } ?? false
        if shouldStayAwake, sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled],
                reason: "Casting a video"
            )
        } else if !shouldStayAwake, let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    // MARK: - Transport controls

    func togglePlayPause() {
        guard let backend, let playback else { return }
        switch backend {
        case .chromecast(let client, _):
            Task {
                if playback.state == .playing {
                    try? await client.pause()
                } else {
                    try? await client.play()
                }
            }
        case .airplay:
            if playback.state == .playing {
                airplay.pause()
            } else {
                airplay.play()
            }
        }
    }

    func seek(to seconds: Double) {
        guard let backend else { return }
        switch backend {
        case .chromecast(let client, _):
            Task { try? await client.seek(to: seconds) }
        case .airplay:
            airplay.seek(to: seconds)
        }
    }

    /// Jumps back (negative) or ahead by a number of seconds.
    func skip(by seconds: Double) {
        guard let playback else { return }
        let upperBound = playback.duration.map { max($0 - 1, 0) } ?? .greatestFiniteMagnitude
        let target = min(max(playback.position + seconds, 0), upperBound)
        self.playback?.position = target
        seek(to: target)
    }

    func setVolume(_ level: Double) {
        guard case .chromecast(let client, _) = backend else { return }
        Task { try? await client.setVolume(level) }
    }

    func stopPlayback() {
        Task { await stopSession() }
    }

    // MARK: - Teardown

    /// True while quitting needs to wait for `shutdown()`.
    var needsShutdown: Bool {
        backend != nil || hlsSession != nil || serverStarted || subtitleDirectory != nil
    }

    /// Stops everything before the app quits: the device stops asking a
    /// server that is about to vanish, ffmpeg exits, temporary files go.
    func shutdown() async {
        await stopSession()
        discardPreparedSubtitles()
        await server.stop()
        serverStarted = false
    }

    /// - Parameters:
    ///   - notifyDevice: tell the device to stop (false when it already has).
    ///   - finished: the video played to its end, so it is not offered for
    ///     resuming.
    private func stopSession(notifyDevice: Bool = true, finished: Bool = false) async {
        statusTask?.cancel()
        statusTask = nil
        let endedBackend = backend
        let endedFile = activeFile
        let endedPlayback = playback
        let endedHLS = hlsSession
        let endedSubtitleDirectory = activeSubtitleDirectory
        activeSubtitleDirectory = nil
        backend = nil
        activeFile = nil
        activeAudioIndex = nil
        activeBurnInIndex = nil
        loadedSubtitleIDs = []
        playback = nil
        hlsSession = nil
        updateSleepPrevention()

        switch endedBackend {
        case .chromecast(let client, _):
            if notifyDevice {
                try? await client.stop()
            }
            await client.disconnect()
        case .airplay:
            airplay.stop()
        case nil:
            break
        }

        // Final position save so quitting mid-film resumes precisely; a
        // finished film is saved at its end, which takes it off the list.
        if let endedFile, let endedPlayback, endedPlayback.position > 0 || finished {
            let duration = endedPlayback.duration ?? 0
            await history.update(
                path: endedFile.path,
                title: endedPlayback.title,
                position: finished ? duration : endedPlayback.position,
                duration: duration,
                deviceName: endedPlayback.deviceName
            )
            await refreshHistory()
        }

        if let endedHLS {
            await server.unregister(sessionId: endedHLS.id)
            await endedHLS.stop()
        }
        await server.unshareAll()
        if let endedSubtitleDirectory, endedSubtitleDirectory != subtitleDirectory {
            try? FileManager.default.removeItem(at: endedSubtitleDirectory)
        }
    }
}
