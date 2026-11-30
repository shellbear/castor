import Foundation

// What the app shows when something fails. Each message says what went wrong
// in the viewer's terms and, where there is one, what to try.

extension Planner.PlanError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noVideoStream:
            return "This file has no video track."
        }
    }
}

extension CastClient.CastError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .appLaunchFailed:
            return "The device did not open its media player. Check that it is on and try again."
        case .loadFailed:
            return "The device refused this video. Turning on compatibility mode may help."
        case .noActiveSession:
            return "Nothing is being cast right now."
        }
    }
}

extension CastChannel.ChannelError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notConnected, .remoteClosed:
            return "The connection to the device was lost."
        case .timeout:
            return "The device did not answer in time."
        }
    }
}

extension HLSSession.SessionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidFileName:
            return "The device asked for a file Castor does not serve."
        case .timedOutWaiting:
            return "Converting the video took too long to start."
        case .ffmpegFailed(let output):
            let lastLine = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? output
            return "ffmpeg could not convert this video: \(lastLine)"
        case .superseded:
            return "The device asked for another part of the video before this one was ready."
        }
    }
}

extension StreamServer.ServerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .failedToBind:
            return "Castor could not start its local server. Another app may be using its port."
        case .noLocalAddress:
            return "This Mac is not connected to a local network."
        case .notRunning:
            return "Castor's local server is not running."
        }
    }
}

extension Subprocess.Failure: LocalizedError {
    var errorDescription: String? {
        let lastLine = stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return lastLine.isEmpty ? "\(executable) failed." : "\(executable) failed: \(lastLine)"
    }
}
