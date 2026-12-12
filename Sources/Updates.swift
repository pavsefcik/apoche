import AppKit

/// "Check for Updates…" without an updater framework.
///
/// There is no Sparkle, no feed and no notarised release pipeline yet, so this
/// deliberately does not pretend: it reads an optional `ApocheUpdateFeedURL`
/// from Info.plist (a small JSON document — `{"version": "0.3.0", "url": "…"}`)
/// and, when that key is absent, says so instead of claiming "up to date"
/// against a feed that does not exist. Adding the key to Info.plist turns the
/// real check on without touching this code.
@MainActor
final class UpdateCheck {
    static let shared = UpdateCheck()

    private struct Feed: Decodable {
        let version: String
        let url: String?
    }

    private static let feedKey = "ApocheUpdateFeedURL"

    func run() {
        guard let raw = Bundle.main.infoDictionary?[Self.feedKey] as? String,
              let feedURL = URL(string: raw) else {
            show(
                title: "No update feed yet",
                message: """
                Apoché \(Self.currentVersion) is the version installed on this Mac.

                This build has no update feed configured, so there is nothing to compare it \
                with. Releases are installed by replacing the app in /Applications.
                """
            )
            AppDelegate.log("update check: no \(Self.feedKey) in Info.plist")
            return
        }

        var request = URLRequest(url: feedURL)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: request) { data, _, error in
            let result: Result<Feed, Error>
            if let error {
                result = .failure(error)
            } else if let data, let feed = try? JSONDecoder().decode(Feed.self, from: data) {
                result = .success(feed)
            } else {
                result = .failure(URLError(.cannotParseResponse))
            }
            Task { @MainActor in self.handle(result, feedURL: feedURL) }
        }.resume()
    }

    private func handle(_ result: Result<Feed, Error>, feedURL: URL) {
        switch result {
        case .failure(let error):
            AppDelegate.log("update check failed: \(error.localizedDescription)")
            show(
                title: "Couldn’t check for updates",
                message: "\(feedURL.absoluteString) could not be read: \(error.localizedDescription)"
            )
        case .success(let feed):
            if Self.isNewer(feed.version, than: Self.currentVersion) {
                show(
                    title: "Apoché \(feed.version) is available",
                    message: "You have \(Self.currentVersion).",
                    actionTitle: "Open Download Page",
                    url: feed.url.flatMap(URL.init(string:))
                )
            } else {
                show(
                    title: "Apoché is up to date",
                    message: "\(Self.currentVersion) is the newest version."
                )
            }
        }
    }

    // MARK: Helpers

    static var currentVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = info["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    /// Numeric, dot-separated comparison; anything unparsable is treated as
    /// "not newer" so a malformed feed cannot nag.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func numbers(_ text: String) -> [Int] {
            text.split(separator: "(").first?
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 } ?? []
        }
        let lhs = numbers(candidate)
        let rhs = numbers(current)
        guard !lhs.isEmpty else { return false }
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private func show(title: String, message: String, actionTitle: String? = nil, url: URL? = nil) {
        AppActivation.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        if let actionTitle, url != nil {
            alert.addButton(withTitle: actionTitle)
            alert.addButton(withTitle: "OK")
        } else {
            alert.addButton(withTitle: "OK")
        }
        let response = alert.runModal()
        if response == .alertFirstButtonReturn, let url {
            NSWorkspace.shared.open(url)
        }
    }
}
