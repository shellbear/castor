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

    /// A video waiting in the playlist.
    typealias QueueItem = Playlist.Item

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
    /// Made when first needed: it owns an AVPlayer, which is not free.
    @ObservationIgnored private(set) lazy var airplay = AirPlayController()

    private(set) var devices: [CastDevice] = []
    private(set) var selectedFile: URL? {
        didSet { saveSession() }
    }
    private(set) var selectedMediaInfo: CastorEngine.MediaInfo?
    private(set) var subtitleOptions: [SubtitleOption] = []
    private(set) var isConnecting = false
    /// What the "connecting" wait is currently spent on.
    private(set) var connectingStatus = "Connecting…"
    private(set) var continueWatching: [HistoryEntry] = []
    /// The playlist. The selected video is one of its entries.
    private var playlist = Playlist() {
        didSet { saveSession() }
    }
    var queue: [QueueItem] { playlist.items }
    var playback: Playback? {
        didSet { publishNowPlaying() }
    }
    var errorMessage: String?
    var ffmpegMissing = false

    /// The subtitle to show, by `SubtitleOption.id`; nil for none.
    var selectedSubtitleID: Int? {
        didSet {
            guard selectedSubtitleID != oldValue else { return }
            subtitleSelectionChanged()
            rememberTrackChoice()
        }
    }

    /// The audio track to play, by stream index.
    var selectedAudioIndex: Int? {
        didSet {
            guard selectedAudioIndex != oldValue else { return }
            audioSelectionChanged()
            rememberTrackChoice()
        }
    }

    var forceTranscode: Bool = UserDefaults.standard.bool(forKey: "forceTranscode") {
        didSet { UserDefaults.standard.set(forceTranscode, forKey: "forceTranscode") }
    }

    /// When a video ends, start the next one in the playlist.
    var playsNextAutomatically: Bool = UserDefaults.standard.object(forKey: "playsNextAutomatically") as? Bool ?? true {
        didSet { UserDefaults.standard.set(playsNextAutomatically, forKey: "playsNextAutomatically") }
    }

    /// At launch, put back on the device what was playing when Castor last
    /// stopped running. Off unless asked for: a Mac that restarts should not
    /// turn the television on by itself.
    var resumesOnLaunch: Bool = UserDefaults.standard.bool(forKey: "resumesOnLaunch") {
        didSet { UserDefaults.standard.set(resumesOnLaunch, forKey: "resumesOnLaunch") }
    }

    var opensAtLogin: Bool = LoginItem.isWanted {
        didSet {
            guard opensAtLogin != oldValue, opensAtLogin != LoginItem.isWanted else { return }
            if let problem = LoginItem.set(opensAtLogin) {
                errorMessage = problem
            }
        }
    }

    private let server = StreamServer()
    private let history: HistoryStore
    private let sessionStore: SessionStore
    /// False until the saved session is back, so launching never overwrites
    /// it with an empty one.
    private var sessionRestored = false
    private var sessionSaveTask: Task<Void, Never>?
    /// False while Castor itself sets the tracks (defaults, a new selection),
    /// so only choices made by hand are remembered.
    private var tracksAreUserChoice = true
    /// Set when the selection came back from the last session: its subtitles
    /// are converted when the menu opens rather than at every launch.
    private var defersSubtitlePreparation = false
    private var serverStarted = false
    private var discoveryTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var backend: Backend?
    private var hlsSession: HLSSession?
    private var activeFile: URL?
    private var activeAudioIndex: Int?
    private var activeBurnInIndex: Int?
    /// The audio tracks the playing stream carries side by side, by stream
    /// index, under the names they have in it. Empty when it carries one.
    private var switchableAudio: [Int: String] = [:]
    private var loadedSubtitleIDs: Set<Int> = []
    private var lastSavedPosition: Double = .infinity
    private var pendingCast: PendingCast?
    private var sleepActivity: (any NSObjectProtocol)?
    private let nowPlaying = NowPlayingBridge()
    private var durationTask: Task<Void, Never>?

    /// Converted subtitles for the selected file: nil until conversion ends.
    private var preparedSubtitles: [Int: URL]?
    private var subtitleDirectory: URL?
    private var subtitleTask: Task<Void, Never>?
    /// The folder the playing session's subtitles are served from.
    private var activeSubtitleDirectory: URL?

    /// - Parameters:
    ///   - history, sessionStore: where things are remembered; tests pass
    ///     their own.
    ///   - isTheApp: false for an instance made by a test, which must not
    ///     search the network, claim the media keys or touch the login item.
    init(
        history: HistoryStore = HistoryStore(),
        sessionStore: SessionStore = SessionStore(),
        isTheApp: Bool = true
    ) {
        self.history = history
        self.sessionStore = sessionStore
        Task {
            await refreshHistory()
            await restoreSession()
        }
        guard isTheApp else { return }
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
        LoginItem.restoreIfNeeded()
        nowPlaying.install(.init(
            setPlaying: { [weak self] in self?.setPlaying($0) },
            toggle: { [weak self] in self?.togglePlayPause() },
            stop: { [weak self] in self?.stopPlayback() },
            skip: { [weak self] in self?.skip(by: $0) },
            seek: { [weak self] in
                self?.playback?.position = $0
                self?.seek(to: $0)
            },
            next: { [weak self] in self?.playNext() },
            previous: { [weak self] in self?.playPrevious() }
        ))
    }

    private func publishNowPlaying() {
        nowPlaying.update(playback.map {
            .init(
                title: $0.title,
                deviceName: $0.deviceName,
                isPlaying: $0.state == .playing || $0.state == .buffering,
                position: $0.position,
                duration: $0.duration,
                hasNext: nextInQueue != nil,
                hasPrevious: previousInQueue != nil
            )
        })
    }

    // MARK: - Playlist

    /// Adds videos (and the videos inside folders) to the playlist. The first
    /// new one becomes the selection when nothing is selected yet.
    func add(_ urls: [URL]) {
        let videos = VideoFiles.expand(urls)
        guard !videos.isEmpty else { return }
        playlist.add(videos)
        if selectedFile == nil, let first = videos.first {
            selectFile(first)
        }
        loadMissingDurations()
    }

    /// Several videos opened at once (Finder, `open -a Castor`): queued, and
    /// unless something is playing the first of them becomes the selection,
    /// whatever was selected before.
    func open(_ urls: [URL]) {
        add(urls)
        if playback == nil, !isConnecting, let first = VideoFiles.expand(urls).first {
            selectFile(first)
        }
    }

    /// Selects a playlist entry; while something plays, plays it there.
    func choose(_ item: QueueItem) {
        guard item.url != activeFile || playback == nil else { return }
        guard FileManager.default.fileExists(atPath: item.url.path) else {
            errorMessage = "File no longer exists: \(item.title)"
            playlist.remove(id: item.id)
            return
        }
        let playingOn = playback == nil ? nil : backend
        selectFile(item.url)
        if let playingOn {
            start(item.url, on: playingOn)
        }
    }

    func remove(_ item: QueueItem) {
        playlist.remove(id: item.id)
        publishNowPlaying()
    }

    func clearQueue() {
        // What is selected or playing stays; the rest goes.
        playlist.clear(keeping: [selectedFile, activeFile])
        publishNowPlaying()
    }

    var nextInQueue: QueueItem? {
        playlist.item(after: activeFile ?? selectedFile)
    }

    var previousInQueue: QueueItem? {
        playlist.item(before: activeFile ?? selectedFile)
    }

    func playNext() {
        if let next = nextInQueue { choose(next) }
    }

    func playPrevious() {
        if let previous = previousInQueue { choose(previous) }
    }

    private func start(_ file: URL, on backend: Backend) {
        switch backend {
        case .chromecast(_, let device):
            Task { await startCast(file: file, device: device, startAt: nil) }
        case .airplay:
            Task { await startAirPlaySession(file: file, startAt: nil) }
        }
    }

    /// Reads the length of playlist entries that do not have one yet, one
    /// file at a time so a long playlist never floods the disk.
    private func loadMissingDurations() {
        guard durationTask == nil, let tools = FFTools.locate() else { return }
        durationTask = Task { [weak self] in
            while let self, let item = self.playlist.firstWithoutDuration {
                let info = try? await MediaProber(tools: tools).probe(item.url)
                // Zero marks "could not be read", so it is not tried again.
                self.playlist.setDuration(info?.durationSeconds ?? 0, for: item.url)
            }
            self?.durationTask = nil
        }
    }

    // MARK: - File selection

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.videoTypes + [.folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose videos, or a folder of them, to add to the playlist."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            let hadSelection = selectedFile != nil
            add(panel.urls)
            // Picking a single video means "this one", not "queue it for later".
            if hadSelection, playback == nil, panel.urls.count == 1,
               let only = VideoFiles.expand(panel.urls).first {
                selectFile(only)
            }
        }
    }

    static let videoTypes: [UTType] = {
        var types: [UTType] = [.movie, .mpeg4Movie, .quickTimeMovie, .avi]
        for fileExtension in ["mkv", "webm", "ts", "m2ts"] {
            if let type = UTType(filenameExtension: fileExtension) { types.append(type) }
        }
        return types
    }()

    /// - Parameter defersSubtitles: leave converting the subtitles until the
    ///   menu is opened or the video is cast.
    func selectFile(_ url: URL, defersSubtitles: Bool = false) {
        let url = url.standardizedFileURL
        if playlist.add([url]) {
            loadMissingDurations()
        }
        selectedFile = url
        selectedMediaInfo = nil
        subtitleOptions = []
        setTracks(audio: nil, subtitle: nil)
        errorMessage = nil
        discardPreparedSubtitles()
        defersSubtitlePreparation = defersSubtitles
        probeTask?.cancel()
        probeTask = Task { await probeSelection(url) }
    }

    /// Sets the tracks without recording them as someone's choice.
    private func setTracks(audio: Int?, subtitle: Int?) {
        tracksAreUserChoice = false
        selectedAudioIndex = audio
        selectedSubtitleID = subtitle
        tracksAreUserChoice = true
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

        // What was picked for this video last time wins over the defaults.
        let remembered = await history.entry(forPath: url.path)?.tracks
        guard selectedFile == url, !Task.isCancelled else { return }

        selectedMediaInfo = info
        playlist.setDuration(info.durationSeconds, for: url)
        let options = SubtitleCatalog.options(
            for: info,
            siblingFileNames: SubtitleCatalog.siblingFileNames(of: url)
        )
        subtitleOptions = options
        let tracks = TrackDefaults.resolve(media: info, subtitles: options, remembered: remembered)
        setTracks(audio: tracks.audioStreamIndex, subtitle: tracks.subtitleID)
        if !defersSubtitlePreparation {
            prepareSubtitles(options, for: info, tools: tools)
        }
    }

    /// Converts the selected video's subtitles if that was put off. Called
    /// when the menu opens and before casting.
    func prepareSubtitlesIfNeeded() {
        guard defersSubtitlePreparation, let info = selectedMediaInfo, info.url == selectedFile,
              let tools = FFTools.locate()
        else { return }
        defersSubtitlePreparation = false
        prepareSubtitles(subtitleOptions, for: info, tools: tools)
    }

    /// Remembers the tracks now selected as this video's.
    private func rememberTrackChoice() {
        guard tracksAreUserChoice, let file = selectedFile, selectedMediaInfo?.url == file else { return }
        let subtitle: TrackChoice.Subtitle = subtitleOptions
            .first { $0.id == selectedSubtitleID }
            .map { .named($0.label) } ?? .off
        let choice = TrackChoice(audioStreamIndex: selectedAudioIndex, subtitle: subtitle)
        let title = file.deletingPathExtension().lastPathComponent
        Task { await history.setTracks(choice, path: file.path, title: title) }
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
        prepareSubtitlesIfNeeded()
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
        guard let deviceName = entry.deviceName else { return }
        if deviceName.hasPrefix("AirPlay") {
            // Castor cannot pick an Apple TV for you (macOS only lets a person
            // do that), but it can have the video ready for when you do.
            startAirPlay()
        } else {
            cast(toDeviceNamed: deviceName, reportsFailure: false)
        }
    }

    // MARK: - Saved session

    /// Writes the playlist and selection. Writes queue up behind each other,
    /// so the file always ends on the latest state.
    private func saveSession() {
        guard sessionRestored else { return }
        let paths = playlist.items.map(\.url.path)
        let selected = selectedFile?.path
        updateSession { session in
            session.playlist = paths
            session.selectedPath = selected
        }
    }

    private func updateSession(_ change: @escaping @Sendable (inout SavedSession) -> Void) {
        let store = sessionStore
        let previous = sessionSaveTask
        sessionSaveTask = Task {
            await previous?.value
            await store.update(change)
        }
    }

    /// Puts back the playlist and selection of the last run and, when asked
    /// to, the video that was playing.
    /// Returns once everything queued for the saved session is on disk.
    func flushSavedSession() async {
        await sessionSaveTask?.value
    }

    /// True once the last session has been put back (or found empty).
    private(set) var hasRestoredSession = false

    private func restoreSession() async {
        defer { hasRestoredSession = true }
        let saved = await sessionStore.load().keepingFiles { FileManager.default.fileExists(atPath: $0) }
        // Videos opened while this loaded come after what was already there.
        let openedAtLaunch = playlist.items.map(\.url)
        var restored = Playlist(urls: saved.playlist.map { URL(fileURLWithPath: $0) })
        restored.add(openedAtLaunch)
        let startedByOpening = selectedFile != nil || playback != nil || isConnecting
        sessionRestored = true
        playlist = restored
        loadMissingDurations()

        // The note is for this launch only; playing writes a new one.
        if saved.interrupted != nil {
            updateSession { $0.interrupted = nil }
        }
        guard !startedByOpening else { return }
        if resumesOnLaunch, let interrupted = saved.interrupted,
           let entry = await history.entry(forPath: interrupted.path), entry.isResumable {
            Self.log.info("Resuming what was playing when Castor last quit")
            resume(entry)
        } else if let selected = saved.selectedPath {
            selectFile(URL(fileURLWithPath: selected), defersSubtitles: true)
        }
    }

    /// Notes what is playing, for resuming at the next launch.
    private func markInterrupted(_ file: URL, deviceName: String) {
        let marker = SavedSession.Interrupted(path: file.path, deviceName: deviceName)
        updateSession { $0.interrupted = marker }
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
            // A folder stands for the videos inside it.
            let videos = VideoFiles.expand([file])
            guard let first = videos.first else {
                errorMessage = FileManager.default.fileExists(atPath: file.path)
                    ? "No videos in \(file.lastPathComponent)."
                    : "File not found: \(file.lastPathComponent)"
                return
            }
            add(videos)
            selectFile(first)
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
        renditions: [HLSSubtitleRendition] = [],
        separateAudioTracks: Bool = false
    ) async throws -> (url: URL, contentType: String, info: CastorEngine.MediaInfo, plan: PlayPlan, audio: [HLSAudioRendition]) {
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
                burnInSubtitleStreamIndex: selectedFile == file ? selectedBurnInIndex : nil,
                separateAudioTracks: separateAudioTracks
            )
        )
        Self.log.info("Plan: \(plan.summary, privacy: .public)")

        await stopSession()

        if plan.isDirectPlay {
            let url = try await server.share(file)
            return (url, MIMEType.forPathExtension(file.pathExtension), info, plan, [])
        }
        let session = try HLSSession(media: info, plan: plan, tools: tools, subtitles: renditions)
        try await session.start()
        let url = try await server.register(session)
        hlsSession = session
        return (url, "application/vnd.apple.mpegurl", info, plan, session.audio)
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
            markInterrupted(file, deviceName: device.name)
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
                renditions: renditions,
                // An Apple TV switches between audio tracks sent side by
                // side, so changing language does not reload the video.
                separateAudioTracks: true
            )
            let audioNames = Dictionary(uniqueKeysWithValues: media.audio.map { ($0.streamIndex, $0.name) })
            let startTime: Double
            if let startAt {
                startTime = startAt
            } else {
                startTime = await resumePosition(for: file)
            }
            airplay.load(
                url: media.url,
                startTime: startTime,
                subtitleName: renditions.first { $0.id == selectedSubtitleID }?.name,
                audioName: media.plan.audioStreamIndex.flatMap { audioNames[$0] }
            )
            backend = .airplay
            activeFile = file
            switchableAudio = audioNames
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
            markInterrupted(file, deviceName: "AirPlay")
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
        guard isPlayingSelectedFile, let selected = selectedAudioIndex, selected != activeAudioIndex else { return }
        if case .airplay = backend, let name = switchableAudio[selected] {
            // Already in the stream: the sound changes, the picture carries on.
            airplay.selectAudio(named: name)
            activeAudioIndex = selected
            return
        }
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
        // Read before the session is torn down: where it played, what follows.
        let endedOn = backend
        let next = finished && playsNextAutomatically ? nextInQueue : nil
        Task {
            await stopSession(notifyDevice: false, finished: finished)
            guard let next, let endedOn, playback == nil, !isConnecting,
                  FileManager.default.fileExists(atPath: next.url.path)
            else { return }
            Self.log.info("Playing the next video in the playlist")
            selectFile(next.url)
            start(next.url, on: endedOn)
        }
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

    /// Play or pause explicitly (media keys send one or the other).
    func setPlaying(_ playing: Bool) {
        guard let playback, (playback.state == .playing) != playing else { return }
        togglePlayPause()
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
        // Quitting mid-film leaves the note that lets the next launch resume.
        await stopSession(keepsResumeNote: true)
        discardPreparedSubtitles()
        await server.stop()
        serverStarted = false
        await sessionSaveTask?.value
    }

    /// - Parameters:
    ///   - notifyDevice: tell the device to stop (false when it already has).
    ///   - finished: the video played to its end, so it is not offered for
    ///     resuming.
    ///   - keepsResumeNote: Castor is quitting, not being told to stop.
    private func stopSession(
        notifyDevice: Bool = true,
        finished: Bool = false,
        keepsResumeNote: Bool = false
    ) async {
        statusTask?.cancel()
        statusTask = nil
        if !keepsResumeNote, playback != nil {
            updateSession { $0.interrupted = nil }
        }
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
        switchableAudio = [:]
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

#if DEBUG
extension AppState {
    /// Fills the menu with a film in progress, for layout snapshots
    /// (`CASTOR_UI_SNAPSHOT=/path.png`, see AppDelegate).
    func loadSnapshotFixture(playing: Bool) {
        let folder = URL(fileURLWithPath: "/Films/Series")
        let names = ["Twin Peaks S01E01.mkv", "Twin Peaks S01E02.mkv", "Twin Peaks S01E03.mkv", "Les reportages de Vincent Lagaf - le péril jeune.mkv"]
        playlist = Playlist(urls: names.map { folder.appendingPathComponent($0) })
        for (item, duration) in zip(queue, [2827.0, 3251, 2806, 4891]) {
            playlist.setDuration(duration, for: item.url)
        }
        selectedFile = queue[1].url
        selectedMediaInfo = MediaInfo(
            url: queue[1].url,
            container: "matroska,webm",
            durationSeconds: 3251,
            video: [VideoStream(index: 0, codec: "hevc", width: 1920, height: 1080, pixelFormat: "yuv420p10le")],
            audio: [
                AudioStream(index: 1, codec: "eac3", channels: 6, language: "eng", isDefault: true),
                AudioStream(index: 2, codec: "aac", channels: 2, language: "fre"),
            ],
            subtitles: []
        )
        subtitleOptions = [
            SubtitleOption(id: 3, label: "English", language: "eng", source: .embedded(streamIndex: 3)),
            SubtitleOption(id: 4, label: "French (burned in)", language: "fre", source: .burnIn(streamIndex: 4)),
        ]
        setTracks(audio: 1, subtitle: 3)
        if playing {
            playback = Playback(
                deviceName: "Living Room TV", title: queue[1].title, state: .playing,
                position: 1184, duration: 3251, volume: 0.6
            )
        }
    }
}
#endif
