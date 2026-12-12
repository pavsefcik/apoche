import Foundation

/// The one place that knows where the app keeps its files.
///
/// Every store used to rebuild `~/Library/Application Support/Apoché` by hand;
/// a rename or a sandbox container would have had to be repeated in six files.
enum AppPaths {
    static let supportDirectory: URL = {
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
