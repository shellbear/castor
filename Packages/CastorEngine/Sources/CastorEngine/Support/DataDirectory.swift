import Foundation

/// Where Castor keeps what it remembers between launches.
enum DataDirectory {
    /// `~/Library/Application Support/Castor`, or the folder named by
    /// `CASTOR_DATA_DIR` (for trying things without touching real history).
    static func resolve(
        _ override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override {
            return override
        }
        if let path = environment["CASTOR_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Castor", isDirectory: true)
    }
}
