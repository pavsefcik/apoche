import Foundation

/// The one place that knows where the app keeps its files.
enum AppPaths {
    static let supportDirectory: URL = {
        if let override = ProcessInfo.processInfo.environment["APOCHE_DATA_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return base.appendingPathComponent("Apoché", isDirectory: true)
    }()

    static func file(_ name: String) -> URL {
        supportDirectory.appendingPathComponent(name, isDirectory: false)
    }
}
