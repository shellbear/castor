import Foundation

/// What a particular ffmpeg build can do. Castor prefers Apple's own
/// encoders and GPU filters and falls back when a build lacks them.
public struct FFCapabilities: Sendable, Equatable {
    /// AudioToolbox AAC encoder: faster and better sounding than ffmpeg's.
    public var hasAudioToolboxAAC: Bool
    /// GPU scaler for VideoToolbox frames.
    public var hasVideoToolboxScaler: Bool

    public init(hasAudioToolboxAAC: Bool, hasVideoToolboxScaler: Bool) {
        self.hasAudioToolboxAAC = hasAudioToolboxAAC
        self.hasVideoToolboxScaler = hasVideoToolboxScaler
    }

    /// Assumes nothing optional is present.
    public static let minimal = FFCapabilities(hasAudioToolboxAAC: false, hasVideoToolboxScaler: false)

    init(encoderList: String, filterList: String) {
        func lists(_ name: String, in text: String) -> Bool {
            text.split(whereSeparator: \.isNewline).contains { line in
                line.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first.map(String.init) == name
            }
        }
        self.init(
            hasAudioToolboxAAC: lists("aac_at", in: encoderList),
            hasVideoToolboxScaler: lists("scale_vt", in: filterList)
        )
    }
}

extension FFTools {
    /// Asks ffmpeg what it supports; asked once per binary, then remembered.
    public func capabilities() async -> FFCapabilities {
        await CapabilityCache.shared.capabilities(for: self)
    }
}

private actor CapabilityCache {
    static let shared = CapabilityCache()
    private var known: [String: FFCapabilities] = [:]

    func capabilities(for tools: FFTools) async -> FFCapabilities {
        let key = tools.ffmpeg.path
        if let cached = known[key] {
            return cached
        }
        async let encoders = try? Subprocess.run(tools.ffmpeg, arguments: ["-hide_banner", "-encoders"])
        async let filters = try? Subprocess.run(tools.ffmpeg, arguments: ["-hide_banner", "-filters"])
        guard let encoderData = await encoders, let filterData = await filters else {
            return .minimal
        }
        let detected = FFCapabilities(
            encoderList: String(decoding: encoderData, as: UTF8.self),
            filterList: String(decoding: filterData, as: UTF8.self)
        )
        known[key] = detected
        return detected
    }
}
