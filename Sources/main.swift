import AppKit

// CLI hooks run before NSApplication exists so they work in a plain shell
// (scripts/smoke.sh drives them unattended).

/// Options that make the app open the HUD on launch for scripted layout QA.
struct LaunchOptions {
    static var showMode: HUDModel.Mode?
    static var demoRows: Int?
    static var testQuery: String?
    static var testKeys: [String] = []
}

@discardableResult
func runProcess(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe

    do {
        try process.run()
    } catch {
        return (127, error.localizedDescription)
    }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Value following `flag`, so `--show archicad` can be parsed without a
/// dependency on ArgumentParser.
func argumentValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag),
          arguments.indices.contains(index + 1)
    else { return nil }
    return arguments[index + 1]
}

func dataDirectory() -> URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Apoché", isDirectory: true)
}

func quitRunningCopies() {
    let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.pavel.apoche"
    for application in NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    where application.processIdentifier != getpid() {
        application.terminate()
    }
}

/// Prints the Finder context menu the extension contributes. The descriptors
/// come from `FinderMenu`, which is compiled into both targets, so this is the
/// same list the extension turns into NSMenu items.
func runMenuSelfTest() -> Bool {
    var flat: [FinderMenuItem] = []

    func walk(_ items: [FinderMenuItem], indent: String) {
        for item in items {
            print("\(indent)\(item.title) — \(item.action.rawValue)")
            flat.append(item)
            walk(item.children, indent: indent + "  ")
        }
    }

    print(FinderMenu.title)
    walk(FinderMenu.items, indent: "  ")

    let text = ([FinderMenu.title] + flat.flatMap { [$0.title, $0.action.rawValue] })
        .joined(separator: "\n")
        .lowercased()
    let rebranded = !text.contains("alt right") && !text.contains("altright")

    if flat.isEmpty {
        print("FAIL  menu is empty")
        return false
    }
    if !rebranded {
        print("FAIL  menu contains an Alt Right string")
        return false
    }
    print("· \(flat.count) menu items")
    return true
}

@MainActor
func runSelfTest() -> Bool {
    var failures = 0

    func check(_ name: String, _ passed: Bool, _ detail: String) {
        print("\(passed ? "ok" : "FAIL")  \(name) \(detail)")
        if !passed { failures += 1 }
    }

    let info = Bundle.main.infoDictionary ?? [:]
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    let version = info["CFBundleShortVersionString"] as? String ?? ""
    let build = info["CFBundleVersion"] as? String ?? ""

    check("bundle id", bundleID == "com.pavel.apoche", bundleID)
    check("version", version == "0.1.0" && build == "1", "\(version) (\(build))")

    let bundlePath = Bundle.main.bundlePath
    let signature = runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundlePath])
    check("signature", signature.status == 0, signature.status == 0 ? bundlePath : signature.output.trimmingCharacters(in: .whitespacesAndNewlines))

    let appex = URL(fileURLWithPath: bundlePath)
        .appendingPathComponent("Contents/PlugIns/FinderSync.appex")
    let appexBinary = appex.appendingPathComponent("Contents/MacOS/FinderSync")
    let appexPresent = FileManager.default.fileExists(atPath: appexBinary.path)
    check("appex", appexPresent, appex.path)

    let directory = dataDirectory()
    var dataDirectoryOK = true
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let probe = directory.appendingPathComponent(".selftest-\(getpid())")
        try Data("probe".utf8).write(to: probe)
        try FileManager.default.removeItem(at: probe)
    } catch {
        dataDirectoryOK = false
    }
    check("data dir", dataDirectoryOK, directory.path)

    let identities = runProcess("/usr/bin/security", ["find-identity", "-p", "codesigning"])
    let identityOK = identities.status == 0 && identities.output.contains("Apoche Local Signing")
    check("signing identity", identityOK, "Apoche Local Signing")

    // The three list faces load the migrated data files from disk.
    let bookmarkStore = BookmarkStore()
    bookmarkStore.load()
    check("bookmarks", bookmarkStore.lastError == nil,
          "\(bookmarkStore.bookmarks.count) entries")

    let pathStore = HistoryStore()
    pathStore.load()
    check("path history", pathStore.lastError == nil,
          "\(pathStore.entries.count) entries")

    let copyStore = CopyHistoryStore()
    copyStore.load()
    check("copy history", copyStore.lastError == nil,
          "\(copyStore.rows.count) entries")

    check("migration", FileManager.default.fileExists(atPath: dataDirectory().path),
          dataDirectory().path)

    // The HUD panel is built from the same code the app uses, so a broken
    // configuration fails here instead of only in a screenshot.
    _ = NSApplication.shared
    let hud = HUDController(demoRows: nil)
    check("hud panel", hud.panelIsConfigured(), "borderless nonactivating floating HUD panel")

    let combo = Settings.shared.launcher
    check("hotkey", GlobalHotKey.isAvailable(combo), combo.display)

    let shortcuts = ShortcutConfig.load()
    check("finder shortcuts", shortcuts == .standard,
          "\(shortcuts.copyPath.display) \(shortcuts.pastePath.display) \(shortcuts.mergeWindows.display)")

    // Real focus, not synthesised keystrokes: the panel must be key while it is
    // open, and each list face must put the search field's editor in front.
    let frontmostBefore = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost before: \(frontmostBefore)")
    for mode in [HUDModel.Mode.bookmarks, .paths, .copies] {
        hud.show(mode: mode)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        if let report = hud.focusReport() {
            let fieldEditor = report.firstResponder.contains("Text")
            check("focus \(mode.rawValue)",
                  report.isKeyWindow && fieldEditor && report.canBecomeKey,
                  "key=\(report.isKeyWindow) responder=\(report.firstResponder) canBecomeKey=\(report.canBecomeKey)")
        } else {
            check("focus \(mode.rawValue)", false, "panel missing")
        }
        hud.hide(restoringFocus: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }
    let frontmostAfter = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost after: \(frontmostAfter)")

    return failures == 0
}

let arguments = CommandLine.arguments

if arguments.contains("--version") {
    print("Apoché 0.1.0 (1)")
    exit(0)
}

if arguments.contains("--quit") {
    quitRunningCopies()
    exit(0)
}

if arguments.contains("--list") {
    let instances = Archicad.instances()
    for instance in instances {
        print("\(instance.pid)\t\(instance.project)\t\(instance.memoryLabel)")
    }
    exit(0)
}

if arguments.contains("--menu-selftest") {
    exit(runMenuSelfTest() ? 0 : 1)
}

if arguments.contains("--selftest") {
    exit(MainActor.assumeIsolated { runSelfTest() } ? 0 : 1)
}

if let raw = argumentValue("--show", in: arguments) {
    guard let mode = HUDModel.Mode(rawValue: raw) else {
        FileHandle.standardError.write(Data("Unknown mode '\(raw)'; use archicad|bookmarks|paths|copies\n".utf8))
        exit(2)
    }
    LaunchOptions.showMode = mode
}

if let raw = argumentValue("--demo-rows", in: arguments), let rows = Int(raw) {
    LaunchOptions.demoRows = max(rows, 0)
}

if let raw = argumentValue("--query", in: arguments) {
    LaunchOptions.testQuery = raw
}

if let raw = argumentValue("--press", in: arguments) {
    LaunchOptions.testKeys = raw.split(separator: ",").map(String.init)
}

// macOS 26 stamps SF Symbol images onto standard menu rows. This app supplies
// its own rows and wants no automatic icon column, so switch the feature off
// before NSApplication creates any menu.
UserDefaults.standard.set(false, forKey: "NSMenuEnableActionImages")

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.run()
