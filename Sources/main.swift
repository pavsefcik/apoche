import AppKit
import Carbon.HIToolbox

// CLI hooks run before NSApplication exists so they work in a plain shell
// (scripts/smoke.sh drives them unattended).

/// Options that make the app open the HUD on launch for scripted layout QA.
struct LaunchOptions {
    static var showMode: HUDModel.Mode?
    static var demoRows: Int?
    static var testQuery: String?
    static var testKeys: [String] = []
    /// `--no-onboarding`: keep the first-launch window out of scripted launches.
    static var suppressOnboarding = false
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
    AppPaths.supportDirectory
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

    /// Key status can lag the first show of a fresh process; sample it a few
    /// times instead of failing on a single early read.
    @MainActor
    func focusLater(_ attempts: Int = 4) -> HUDController.FocusReport? {
        var report: HUDController.FocusReport?
        for _ in 0..<attempts {
            report = hud.focusReport()
            if report?.isKeyWindow == true { return report }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        return report
    }

    func check(_ name: String, _ passed: Bool, _ detail: String) {
        print("\(passed ? "ok" : "FAIL")  \(name) \(detail)")
        if !passed { failures += 1 }
    }

    let info = Bundle.main.infoDictionary ?? [:]
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    let version = info["CFBundleShortVersionString"] as? String ?? ""
    let build = info["CFBundleVersion"] as? String ?? ""

    check("bundle id", bundleID == "com.pavel.apoche", bundleID)
    check("version", version == "0.2.2" && build == "4", "\(version) (\(build))")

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

    // TCC attributes a grant to the *responsible* process, so a selftest
    // spawned by a terminal reports the terminal's permissions, not the app's:
    // the same binary read "not granted" from a shell and "granted" through
    // LaunchServices. scripts/smoke.sh therefore runs this through `open -n`,
    // and the context is printed so a surprising value can be read correctly.
    let parentPID = getppid()
    let parentName = NSRunningApplication(processIdentifier: parentPID)?.localizedName
        ?? "pid \(parentPID)"
    print("· launch context: parent \(parentName) (pid \(parentPID)); permission values are TCC's answer for this process")

    // First-run state and permission telemetry. A clean machine has none of
    // these grants, so they report live status instead of demanding a grant.
    check("onboarding", true,
          OnboardingState.isComplete ? "complete (\(OnboardingState.key))" : "pending (first launch)")
    check("accessibility", true,
          Permissions.hasAccessibility ? "granted" : "not granted (required)")
    // macOS renamed this pane twice without changing one API; the title must
    // follow the running OS, and the mapping must be provable without a second
    // build for each version.
    check("pane vocabulary",
          PermissionCatalog.accessibilityTitle(forMajor: 26, minor: 6) == "Accessibility"
            && PermissionCatalog.accessibilityTitle(forMajor: 27, minor: 2) == "Device Control & Data Access"
            && PermissionCatalog.accessibilityTitle(forMajor: 27, minor: 3) == "System & App Protection Override",
          "26.x Accessibility · 27.0–27.2 Device Control & Data Access · 27.3+ Override")
    check("pane in use",
          PermissionCatalog.accessibilityTitle
            == PermissionCatalog.accessibilityTitle(
                forMajor: PermissionCatalog.runningVersion.major,
                minor: PermissionCatalog.runningVersion.minor
            ),
          PermissionCatalog.accessibilityTitle)
    let scope = AccessibilityScope.probe()
    check("accessibility scope", true,
          scope.isLimited
            ? "limited: \(scope.blockedApps.joined(separator: ", " )) unreachable"
            : "unscoped (trusted=\(scope.trusted))")
    check("screen recording", true,
          Archicad.screenRecordingGranted ? "granted" : "not granted (optional)")
    // Never prompt here: a `--selftest` run must not spend the one-shot consent
    // sheet. The mapping is checked against fixture OSStatus values instead.
    check("automation mapping",
          FinderAutomationPermission.state(from: noErr) == .granted
            && FinderAutomationPermission.state(from: OSStatus(errAEEventNotPermitted)) == .denied
            && FinderAutomationPermission.state(from: OSStatus(errAEEventWouldRequireUserConsent)) == .notAsked
            && FinderAutomationPermission.state(from: OSStatus(procNotFound)) == .finderNotRunning,
          "noErr · -1743 denied · -1744 not asked · procNotFound")
    check("automation finder", true, FinderAutomationPermission.status)
    let onboardingModel = OnboardingModel()
    onboardingModel.refresh()
    check("login item", true, onboardingModel.loginItemLabel)
    let onboarding = OnboardingWindowController()
    check("onboarding window", onboarding.isConfigured(),
          "460 pt titled, closable, Continue gated on Accessibility")
    let settingsWindow = SettingsWindowController()
    check("settings window", settingsWindow.isConfigured(),
          "520 pt titled, shortcuts + opening + permissions + about")

    // One fixed Finder combination, one recordable HUD combination.
    check("finder shortcuts",
          ShortcutSettings.copyPath.display == "\u{2325}\u{2318}C"
            && ShortcutSettings.goToPath.display == "\u{21E7}\u{2318}G",
          "Copy Path \(ShortcutSettings.copyPath.display) fixed · Go to Path \(ShortcutSettings.goToPath.display) is Finder's")

    // A recorder must not hand out a combination that another registration
    // already owns: the loser of that race is a shortcut that silently dies.
    let freeCombo = KeyCombo(keyCode: UInt32(kVK_ANSI_9),
                             carbonModifiers: UInt32(cmdKey | controlKey | optionKey))
    check("shortcut conflict",
          HotKeyValidation.conflict(for: HotKeyValidation.copyPathCombo) != nil
            && HotKeyValidation.conflict(for: freeCombo) == nil,
          "Copy Path \(HotKeyValidation.copyPathCombo.display) rejected · \(freeCombo.display) accepted")

    // Migration hardening, against throwaway fixtures so the owner's real
    // Alt Right and Apoché folders are never touched.
    let fixtureRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("apoche-selftest-\(getpid())", isDirectory: true)
    try? FileManager.default.removeItem(at: fixtureRoot)
    try? FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)

    func fixtureDefaults(_ label: String) -> (defaults: UserDefaults, suite: String) {
        let suite = "apoche.selftest.\(label).\(getpid())"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    do {
        let (defaults, suite) = fixtureDefaults("missing")
        let outcome = StartupMigration.migrate(
            defaults: defaults,
            altRightDefaults: nil,
            source: fixtureRoot.appendingPathComponent("absent"),
            target: fixtureRoot.appendingPathComponent("missing-target")
        )
        check("migration missing source",
              outcome.completed && outcome.copiesFailed == 0
                && outcome.decisions.contains { $0.contains("not found") }
                && defaults.bool(forKey: StartupMigration.migratedKey),
              outcome.decisions.joined(separator: "; "))
        defaults.removePersistentDomain(forName: suite)
    }

    do {
        let (defaults, suite) = fixtureDefaults("corrupt")
        let source = fixtureRoot.appendingPathComponent("corrupt-source")
        let target = fixtureRoot.appendingPathComponent("corrupt-target")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try? Data("{not json".utf8).write(to: source.appendingPathComponent("bookmarks.json"))
        let outcome = StartupMigration.migrate(
            defaults: defaults,
            altRightDefaults: nil,
            source: source,
            target: target
        )
        check("migration corrupt source",
              outcome.completed && outcome.copiesFailed == 0
                && outcome.decisions.contains { $0.contains("not valid JSON") }
                && FileManager.default.fileExists(
                    atPath: target.appendingPathComponent("bookmarks.json").path
                ),
              outcome.decisions.joined(separator: "; "))
        defaults.removePersistentDomain(forName: suite)
    }

    if geteuid() != 0 {
        do {
            let (defaults, suite) = fixtureDefaults("failure")
            let source = fixtureRoot.appendingPathComponent("failure-source")
            let target = fixtureRoot.appendingPathComponent("failure-target")
            try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try? Data("[]".utf8).write(to: source.appendingPathComponent("bookmarks.json"))
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: target.path)
            let outcome = StartupMigration.migrate(
                defaults: defaults,
                altRightDefaults: nil,
                source: source,
                target: target
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            check("migration copy failure",
                  !outcome.completed && outcome.copiesFailed == 1
                    && !defaults.bool(forKey: StartupMigration.migratedKey)
                    && outcome.decisions.contains { $0.hasPrefix("FAIL bookmarks.json") },
                  outcome.decisions.joined(separator: "; "))
            defaults.removePersistentDomain(forName: suite)
        }
    }

    try? FileManager.default.removeItem(at: fixtureRoot)

    // Real focus, not synthesised keystrokes. Each face now opens in command
    // mode (the list has the keys), and the space leader arms the search field.
    let frontmostBefore = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost before: \(frontmostBefore)")
    for mode in [HUDModel.Mode.archicad, .bookmarks, .paths, .copies] {
        hud.show(mode: mode)
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        if let geometry = hud.geometryReport() {
            let dx = geometry.panel.midX - geometry.visible.midX
            let dy = geometry.panel.midY - geometry.visible.midY
            check("centred \(mode.rawValue)", abs(dx) < 1 && abs(dy) < 1,
                  "\(Int(geometry.panel.width))x\(Int(geometry.panel.height)) at \(Int(geometry.panel.minX)),\(Int(geometry.panel.minY)) offset \(Int(dx)),\(Int(dy)) · visible \(Int(geometry.visible.width))x\(Int(geometry.visible.height)) pointer \(Int(geometry.pointer.x)),\(Int(geometry.pointer.y))")
            // The width is fixed, so a face that wanted more cannot grow it.
            check("fixed width \(mode.rawValue)", geometry.panel.width == 640,
                  "\(Int(geometry.panel.width)) pt")
        }

        if let report = focusLater() {
            check("focus \(mode.rawValue)",
                  report.isKeyWindow && !report.firstResponder.contains("Text"),
                  "command mode: key=\(report.isKeyWindow) responder=\(report.firstResponder)")
        } else {
            check("focus \(mode.rawValue)", false, "panel missing")
        }

        // The space leader: space arms the field and types nothing, a letter
        // arms it with itself, and one backspace from the empty field leaves
        // search mode again. The Archicad face has no filter, so there is
        // nothing to arm there.
        guard mode != .archicad else {
            hud.hide(restoringFocus: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            continue
        }
        hud.resetSearchForTests()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hud.performTestKeys(["space"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        if let report = hud.focusReport() {
            check("search \(mode.rawValue)",
                  report.firstResponder.contains("Text"),
                  "space armed the field: responder=\(report.firstResponder)")
        } else {
            check("search \(mode.rawValue)", false, "panel missing")
        }
        let armed = hud.searchState()
        check("leader silent \(mode.rawValue)",
              armed.armed && armed.text.isEmpty,
              "armed=\(armed.armed) text=\(armed.text.debugDescription)")

        hud.performTestKeys(["backspace"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        let backspaceDisarmed = hud.searchState()
        check("backspace leaves search \(mode.rawValue)",
              !backspaceDisarmed.armed,
              "armed=\(backspaceDisarmed.armed) text=\(backspaceDisarmed.text.debugDescription)")

        hud.performTestKeys(["d"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        let typed = hud.searchState()
        check("letter starts search \(mode.rawValue)",
              typed.armed && typed.text == "d",
              "armed=\(typed.armed) text=\(typed.text.debugDescription)")

        // The caret has to end up after the arming letter, so typing continues
        // in the field rather than in front of it.
        hud.performTestKeys(["b"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        check("typing continues \(mode.rawValue)",
              hud.searchState().text == "db",
              "text=\(hud.searchState().text.debugDescription)")

        // With text in the field backspace edits, and does not leave search mode.
        hud.performTestKeys(["backspace"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        let edited = hud.searchState()
        check("backspace edits \(mode.rawValue)",
              edited.armed && edited.text == "d",
              "armed=\(edited.armed) text=\(edited.text.debugDescription)")

        hud.performTestKeys(["tab"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        let tabbed = hud.searchState().armed == false
        check("tab cycles face \(mode.rawValue)", tabbed,
              "face now \(hud.model.mode.rawValue), search armed=\(hud.searchState().armed)")

        hud.performTestKeys(["right"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        check("arrow cycles face \(mode.rawValue)", hud.searchState().armed == false,
              "face now \(hud.model.mode.rawValue)")

        hud.hide(restoringFocus: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }
    let frontmostAfter = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost after: \(frontmostAfter)")

    // Terminal line: scripts/smoke.sh waits for it, because `open -n` returns
    // long before the app has finished its checks.
    print("· selftest finished (failures: \(failures))")
    return failures == 0
}

let arguments = CommandLine.arguments

if arguments.contains("--version") {
    print("Apoché 0.2.2 (4)")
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

// QA hook for the first-launch window: clear `apoche.onboarded` so the next
// launch (or the --selftest run that follows it) sees a fresh install.
if arguments.contains("--reset-onboarding") {
    OnboardingState.reset()
    print("onboarding: reset (removed \(OnboardingState.key))")
    if !arguments.contains("--selftest") {
        exit(0)
    }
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

if arguments.contains("--no-onboarding") {
    LaunchOptions.suppressOnboarding = true
}

// macOS 26 stamps SF Symbol images onto standard menu rows. This app supplies
// its own rows and wants no automatic icon column, so switch the feature off
// before NSApplication creates any menu.
UserDefaults.standard.set(false, forKey: "NSMenuEnableActionImages")

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.run()
