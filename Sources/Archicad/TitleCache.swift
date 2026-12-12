import AppKit

/// Remembers the last known document title per running instance, so instances
/// on other Spaces can still be labelled before their windows become visible.
final class TitleCache {
    static let shared = TitleCache()

    private let defaultsKey = "instanceTitleCache"
    private var storage: [String: String]

    private init() {
        storage = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    private func key(for app: NSRunningApplication) -> String {
        let launched = Int(app.launchDate?.timeIntervalSince1970 ?? 0)
        return "\(app.processIdentifier)-\(launched)"
    }

    func title(for app: NSRunningApplication) -> String? {
        storage[key(for: app)]
    }

    func remember(_ title: String, for app: NSRunningApplication) {
        let key = key(for: app)
        guard storage[key] != title else { return }
        storage[key] = title
        if storage.count > 200 { storage.removeAll() }
        UserDefaults.standard.set(storage, forKey: defaultsKey)
    }

    /// Drop the remembered title – the instance no longer has a document open.
    func forget(for app: NSRunningApplication) {
        guard storage.removeValue(forKey: key(for: app)) != nil else { return }
        UserDefaults.standard.set(storage, forKey: defaultsKey)
    }
}
