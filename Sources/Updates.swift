import AppKit

/// "Check for Updates…" against the latest GitHub release.
///
/// No Sparkle and no feed file: the public repository's release list is the
/// source of truth, fetched only when the menu item is used. Drafts are
/// ignored, prereleases are understood (`0.201.0-rc1` is older than `0.201.0`,
/// so an rc release never nags an app already at the final version), and any
/// network or parse failure says so instead of claiming "up to date".
@MainActor
final class UpdateCheck {
    static let shared = UpdateCheck()

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: String?
        let draft: Bool?
        let prerelease: Bool?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case draft, prerelease, name
        }
    }

    private enum Failure: Error {
        case network(String)
        case http(Int)
        case parse

        var message: String {
            switch self {
            case .network(let detail): return detail
            case .http(let code):
                if code == 403 { return "GitHub's rate limit was reached; try again in an hour." }
                return "GitHub answered with HTTP \(code)."
            case .parse: return "GitHub's answer could not be read."
            }
        }
    }

    private static let releasesURL = URL(
        string: "https://api.github.com/repos/pavsefcik/apoche/releases?per_page=30"
    )!

    func run() {
        var request = URLRequest(url: Self.releasesURL)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Apoche/\(Self.shortVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: Result<[Release], Failure>
            if let error {
                result = .failure(.network(error.localizedDescription))
            } else if let http = response as? HTTPURLResponse,
                      !(200...299).contains(http.statusCode) {
                result = .failure(.http(http.statusCode))
            } else if let data,
                      let releases = try? JSONDecoder().decode([Release].self, from: data) {
                result = .success(releases)
            } else {
                result = .failure(.parse)
            }
            Task { @MainActor in self.handle(result) }
        }.resume()
    }

    private func handle(_ result: Result<[Release], Failure>) {
        switch result {
        case .failure(let failure):
            AppDelegate.log("update check failed: \(failure.message)")
            show(
                title: "Couldn’t check for updates",
                message: failure.message
            )
        case .success(let releases):
            let published = releases.filter { !($0.draft ?? false) }
            guard let latest = published.sorted(by: {
                Self.isNewer($0.tagName, than: $1.tagName)
            }).first else {
                show(
                    title: "No releases published yet",
                    message: "There are no GitHub releases to compare Apoché \(Self.currentVersion) with."
                )
                return
            }

            if Self.isNewer(latest.tagName, than: Self.currentVersion) {
                let name = latest.name?.isEmpty == false ? latest.name! : latest.tagName
                show(
                    title: "\(name) is available",
                    message: "You have Apoché \(Self.currentVersion).",
                    actionTitle: "Open Download Page",
                    url: latest.htmlURL.flatMap(URL.init(string:))
                )
            } else {
                show(
                    title: "Apoché is up to date",
                    message: "\(Self.currentVersion) is the newest version."
                )
            }
        }
    }

    // MARK: Versions

    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static var currentVersion: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(shortVersion) (\(build))"
    }

    /// Semver-ish comparison with an optional leading `v`, an ignored build
    /// suffix (`(5)`), and prerelease tags: numeric core first, then a release
    /// beats a prerelease of the same core, then the prerelease identifiers
    /// compare chunk by chunk (`rc2` < `rc10`, `rc` < `rc1`). An unparsable
    /// version is never newer, so a malformed tag cannot nag.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let lhs = ParsedVersion(candidate), let rhs = ParsedVersion(current) else {
            return false
        }
        let count = max(lhs.core.count, rhs.core.count)
        for index in 0..<count {
            let left = index < lhs.core.count ? lhs.core[index] : 0
            let right = index < rhs.core.count ? rhs.core[index] : 0
            if left != right { return left > right }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (left?, right?): return comparePrerelease(left, right) > 0
        }
    }

    private struct ParsedVersion {
        let core: [Int]
        let prerelease: [String]?

        init?(_ raw: String) {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let paren = text.firstIndex(of: "(") {
                text = String(text[..<paren]).trimmingCharacters(in: .whitespaces)
            }
            if text.hasPrefix("v") || text.hasPrefix("V") {
                text.removeFirst()
            }
            let split = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let coreParts = (split.first.map(String.init) ?? "").split(separator: ".")
            var core: [Int] = []
            for part in coreParts {
                guard let number = Int(part) else { return nil }
                core.append(number)
            }
            guard !core.isEmpty else { return nil }
            self.core = core
            if split.count > 1 {
                self.prerelease = Self.tokens(String(split[1]))
            } else {
                self.prerelease = nil
            }
        }

        /// Splits `rc10` into `["rc", "10"]`, so numbers compare as numbers.
        static func tokens(_ text: String) -> [String] {
            var result: [String] = []
            var current = ""
            var currentIsNumber: Bool?
            for character in text {
                let isNumber = character.isNumber
                if let wasNumber = currentIsNumber, wasNumber != isNumber {
                    result.append(current)
                    current = ""
                }
                current.append(character)
                currentIsNumber = isNumber
            }
            if !current.isEmpty { result.append(current) }
            return result
        }
    }

    private static func comparePrerelease(_ left: [String], _ right: [String]) -> Int {
        for index in 0..<min(left.count, right.count) {
            let lhs = left[index]
            let rhs = right[index]
            if lhs == rhs { continue }
            switch (Int(lhs), Int(rhs)) {
            case let (a?, b?):
                if a != b { return a < b ? -1 : 1 }
            case (nil, nil):
                return lhs < rhs ? -1 : 1
            case (nil, _):
                // Numeric identifiers rank below alphanumeric ones.
                return -1
            case (_, nil):
                return 1
            }
        }
        if left.count == right.count { return 0 }
        return left.count < right.count ? -1 : 1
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
