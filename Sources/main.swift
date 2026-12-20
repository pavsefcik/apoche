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

/// Value following `flag`, so `--show apps` can be parsed without a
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
    check("version", version == "0.201.0-rc5" && build == "9", "\(version) (\(build))")

    let bundlePath = Bundle.main.bundlePath
    let signature = runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundlePath])
    check("signature", signature.status == 0, signature.status == 0 ? bundlePath : signature.output.trimmingCharacters(in: .whitespacesAndNewlines))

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

    // The two list faces load their data files from disk.
    let bookmarkStore = BookmarkStore()
    bookmarkStore.load()
    check("saved paths", bookmarkStore.lastError == nil,
          "\(bookmarkStore.bookmarks.count) entries")

    let copyStore = CopyHistoryStore()
    copyStore.load()
    check("copy history", copyStore.lastError == nil,
          "\(copyStore.rows.count) entries")

    // The HUD panel is built from the same code the app uses, so a broken
    // configuration fails here instead of only in a screenshot.
    _ = NSApplication.shared
    let hud = HUDController(demoRows: nil)
    check("hud panel", hud.panelIsConfigured(), "borderless nonactivating floating HUD panel")

    // The faces: the window list owns `⌘A`, the unified Bookmarks face `⌘B`,
    // Copy History `⌘C`. `⌘P` is free for pinning; retired `paths` maps to
    // Bookmarks.
    let modes = HUDModel.Mode.allCases
    check("faces",
          modes.map(\.rawValue) == ["apps", "bookmarks", "copies"]
            && modes.map(\.number) == [1, 2, 3]
            && modes.map(\.letter) == ["A", "B", "H"]
            && HUDModel.Mode.apps.title == "Apps"
            && HUDModel.Mode.stored("archicad") == .apps
            && HUDModel.Mode.stored("paths") == .bookmarks,
          modes.map { "\($0.number) \($0.letter) \($0.title)" }.joined(separator: " · "))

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

    // Data-folder migration: the path history moved from history.json to
    // path-history.json. Throwaway fixtures, so the owner's real folder is
    // never touched.
    let fixtureRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("apoche-selftest-\(getpid())", isDirectory: true)
    try? FileManager.default.removeItem(at: fixtureRoot)
    try? FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)

    do {
        let folder = fixtureRoot.appendingPathComponent("rename", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = folder.appendingPathComponent("history.json")
        let current = folder.appendingPathComponent("path-history.json")
        try? Data("[]".utf8).write(to: legacy)
        var notes: [String] = []
        let moved = AppPaths.migrateLegacyHistoryFile(in: folder) { notes.append($0) }
        let again = AppPaths.migrateLegacyHistoryFile(in: folder) { notes.append($0) }
        check("legacy history rename",
              moved && !again
                && FileManager.default.fileExists(atPath: current.path)
                && !FileManager.default.fileExists(atPath: legacy.path),
              notes.joined(separator: "; "))

        let both = fixtureRoot.appendingPathComponent("both", isDirectory: true)
        try? FileManager.default.createDirectory(at: both, withIntermediateDirectories: true)
        let legacyBoth = both.appendingPathComponent("history.json")
        let currentBoth = both.appendingPathComponent("path-history.json")
        try? Data("[\"old\"]".utf8).write(to: legacyBoth)
        try? Data("[\"new\"]".utf8).write(to: currentBoth)
        let movedBoth = AppPaths.migrateLegacyHistoryFile(in: both)
        check("legacy history keeps current",
              !movedBoth
                && (try? Data(contentsOf: currentBoth)) == Data("[\"new\"]".utf8)
                && FileManager.default.fileExists(atPath: legacyBoth.path),
              "path-history.json left untouched")

        // Pins: exempt from the cap and from Clear All, and re-copying a pinned
        // entry refreshes its date without moving it.
        let pinFolder = fixtureRoot.appendingPathComponent("pins", isDirectory: true)
        try? FileManager.default.createDirectory(at: pinFolder, withIntermediateDirectories: true)

        let copyStore = CopyHistoryStore(fileURL: pinFolder.appendingPathComponent("copy-history.json"))
        copyStore.record(text: "pinned-one")
        copyStore.setPinned(text: "pinned-one", pinned: true)
        for index in 0..<205 { copyStore.record(text: "u\(index)") }
        let pinnedIndex = copyStore.rows.firstIndex { $0.text == "pinned-one" }
        copyStore.record(text: "pinned-one")
        let pinnedIndexAfterRecopy = copyStore.rows.firstIndex { $0.text == "pinned-one" }
        let pinnedDate = copyStore.rows.first { $0.text == "pinned-one" }?.date
        copyStore.clear()
        check("copy pin cap + clear",
              copyStore.rows.count == 1
                && copyStore.rows.first?.text == "pinned-one"
                && copyStore.rows.first?.pinned == true
                && pinnedIndex != nil && pinnedIndex == pinnedIndexAfterRecopy
                && pinnedDate != nil,
              "pin survived 205 clips and Clear All; position \(pinnedIndex.map(String.init) ?? "?")")

        // Unified saved paths: auto-copied paths are unpinned and capped at
        // 250; pinned entries are exempt and keep their position on re-copy.
        let savedStore = BookmarkStore(fileURL: pinFolder.appendingPathComponent("saved-paths.json"))
        savedStore.record(paths: ["/tmp/pinned-path"])
        savedStore.setPinned(true, path: "/tmp/pinned-path")
        for index in 0..<255 { savedStore.record(paths: ["/tmp/u\(index)"]) }
        let savedPinnedIndex = savedStore.bookmarks.firstIndex { $0.path == "/tmp/pinned-path" }
        savedStore.record(paths: ["/tmp/pinned-path"])
        let savedPinnedAfter = savedStore.bookmarks.firstIndex { $0.path == "/tmp/pinned-path" }
        let unpinnedCount = savedStore.bookmarks.filter { !$0.pinned }.count
        try? savedStore.clear()
        check("saved path pin cap + clear",
              unpinnedCount == BookmarkStore.maxUnpinned
                && savedStore.bookmarks.count == 1
                && savedStore.bookmarks.first?.path == "/tmp/pinned-path"
                && savedStore.bookmarks.first?.pinned == true
                && savedPinnedIndex != nil && savedPinnedIndex == savedPinnedAfter,
              "250 unpinned cap, pin exempt, kept position \(savedPinnedIndex.map(String.init) ?? "?")")

        // Migration merges legacy bookmarks + path-history into bookmarks.json,
        // pins curated bookmarks, dedupes, and removes the obsolete shortcuts.json.
        let migFolder = fixtureRoot.appendingPathComponent("migrate", isDirectory: true)
        try? FileManager.default.createDirectory(at: migFolder, withIntermediateDirectories: true)
        try? Data("[{\"path\":\"/tmp/bm\",\"title\":\"BM\",\"description\":\"\",\"openCount\":2,\"pinned\":false}]".utf8)
            .write(to: migFolder.appendingPathComponent("bookmarks.json"))
        try? Data("[{\"path\":\"/tmp/h1\",\"date\":0,\"pinned\":false},{\"path\":\"/tmp/bm\",\"date\":0,\"pinned\":true,\"description\":\"from history\"},{\"path\":\"/tmp/h2\",\"date\":0,\"pinned\":true}]".utf8)
            .write(to: migFolder.appendingPathComponent("path-history.json"))
        try? Data("{}".utf8).write(to: migFolder.appendingPathComponent("shortcuts.json"))
        var migrationNotes: [String] = []
        let migrated = SavedPathsMigration.migrate(in: migFolder) { migrationNotes.append($0) }
        let migratedAgain = SavedPathsMigration.migrate(in: migFolder)
        let migratedStore = BookmarkStore(fileURL: migFolder.appendingPathComponent("bookmarks.json"))
        migratedStore.load()
        let bm = migratedStore.bookmarks.first { $0.path == "/tmp/bm" }
        let h1 = migratedStore.bookmarks.first { $0.path == "/tmp/h1" }
        let h2 = migratedStore.bookmarks.first { $0.path == "/tmp/h2" }
        check("saved-paths migration",
              migrated && !migratedAgain
                && !FileManager.default.fileExists(atPath: migFolder.appendingPathComponent("shortcuts.json").path)
                && migratedStore.bookmarks.count == 3
                && bm?.pinned == true && bm?.description == "from history" && bm?.openCount == 2
                && h1?.pinned == false && h2?.pinned == true,
              migrationNotes.joined(separator: "; "))

        // rc5 saved-paths.json is renamed to bookmarks.json without merging.
        let renameFolder = fixtureRoot.appendingPathComponent("renamed", isDirectory: true)
        try? FileManager.default.createDirectory(at: renameFolder, withIntermediateDirectories: true)
        try? Data("[{\"path\":\"/tmp/unified\",\"title\":\"Unified\",\"date\":0,\"pinned\":false}]".utf8)
            .write(to: renameFolder.appendingPathComponent("saved-paths.json"))
        let renamed = SavedPathsMigration.migrate(in: renameFolder)
        let renamedStore = BookmarkStore(fileURL: renameFolder.appendingPathComponent("bookmarks.json"))
        renamedStore.load()
        check("saved-paths renamed to bookmarks",
              renamed && renamedStore.bookmarks.count == 1
                && renamedStore.bookmarks.first?.path == "/tmp/unified"
                && !FileManager.default.fileExists(atPath: renameFolder.appendingPathComponent("saved-paths.json").path),
              "rc5 file moved to bookmarks.json intact")

        check("sort order",
              BookmarkSort.allCases.map(\.title) == ["Recently Added", "Relevance", "Name"],
              BookmarkSort.allCases.map(\.title).joined(separator: " · "))

        // Old files without `pinned` still decode, defaulting to unpinned.
        let legacyCopy = pinFolder.appendingPathComponent("legacy-copy.json")
        try? Data("[{\"text\":\"legacy\",\"date\":0}]".utf8).write(to: legacyCopy)
        let legacyCopyStore = CopyHistoryStore(fileURL: legacyCopy)
        legacyCopyStore.load()
        let legacySaved = pinFolder.appendingPathComponent("legacy-saved.json")
        try? Data("[{\"path\":\"/tmp/legacy\",\"title\":\"Legacy\"}]".utf8).write(to: legacySaved)
        let legacySavedStore = BookmarkStore(fileURL: legacySaved)
        legacySavedStore.load()
        check("legacy files without pinned decode",
              legacyCopyStore.lastError == nil && legacyCopyStore.rows.count == 1
                && legacyCopyStore.rows.first?.pinned == false
                && legacyCopyStore.rows.first?.note == ""
                && legacySavedStore.lastError == nil && legacySavedStore.bookmarks.count == 1
                && legacySavedStore.bookmarks.first?.pinned == false
                && legacySavedStore.bookmarks.first?.description == ""
                && legacySavedStore.bookmarks.first?.date == nil,
              "pinned/description/date default")

        // Descriptions: trimmed, persisted, kept when the same entry is copied
        // again, and searchable by the plain byte filter and ask mode.
        let descCopy = CopyHistoryStore(fileURL: pinFolder.appendingPathComponent("desc-copy.json"))
        descCopy.record(text: "hello-world")
        try? descCopy.updateEntry(oldText: "hello-world", newText: "hello-world", description: "  greeting for later  ")
        descCopy.record(text: "hello-world")
        let descRow = descCopy.rows.first
        let copyDescOK = descCopy.rows.count == 1
            && descRow?.note == "greeting for later"
            && descRow?.askText.contains("greeting for later") == true
            && descRow?.searchBytes.range(of: CopyRow.foldToBytes("greeting")) != nil

        let descSaved = BookmarkStore(fileURL: pinFolder.appendingPathComponent("desc-saved.json"))
        descSaved.record(paths: ["/tmp/note-path"])
        if var note = descSaved.bookmarks.first {
            note.description = "project folder"
            note.title = "My Folder"
            try? descSaved.replace(originalPath: note.path, with: note)
        }
        descSaved.record(paths: ["/tmp/note-path"])
        let savedDescOK = descSaved.bookmarks.count == 1
            && descSaved.bookmarks.first?.description == "project folder"
            && descSaved.bookmarks.first?.title == "My Folder"
            && descSaved.bookmarks.first?.pinned == false
        check("descriptions persist + stay searchable", copyDescOK && savedDescOK,
              "recopy keeps the note and title; trimmed; byte filter finds it")

        // Copy editor: changing the text keeps pin/date/position, trims the
        // description, and rejects colliding with another saved copy.
        let editStore = CopyHistoryStore(fileURL: pinFolder.appendingPathComponent("edit-copy.json"))
        editStore.record(text: "before")
        editStore.setPinned(text: "before", pinned: true)
        let editedDate = editStore.rows.first?.date
        try? editStore.updateEntry(oldText: "before", newText: "after", description: "  note  ")
        editStore.record(text: "other")
        var duplicateRejected = false
        do {
            try editStore.updateEntry(oldText: "after", newText: "other", description: "")
        } catch {
            duplicateRejected = true
        }
        let editedRow = editStore.rows.first { $0.text == "after" }
        check("copy editor update",
              editedRow?.note == "note" && editedRow?.pinned == true
                && editedRow?.date == editedDate && duplicateRejected,
              "text/description edited in place; duplicate text rejected")
    }

    // Ask-query helpers: stopword-free tokens, and a snippet that keeps a late
    // mention in a long copy instead of clipping it off.
    let askTokens = AskQuery.tokens("Vater und Sohn")
    let longCopy = String(repeating: "x", count: 140) + " father " + String(repeating: "x", count: 200)
    let lateSnippet = AskQuery.snippet(of: longCopy, limit: 200, keywords: ["father"])
    let earlySnippet = AskQuery.snippet(of: longCopy, limit: 200, keywords: [])
    check("ask query helpers",
          askTokens == ["vater", "sohn"]
            && AskQuery.tokens("the and for").count == 1
            && lateSnippet.contains("father")
            && earlySnippet.contains("father") == false,
          "tokens \(askTokens.joined(separator: ",")) · late mention kept: \(lateSnippet.contains("father"))")

    // Colours are searchable without the model: the derived terms cover the
    // CSS name, the other notations and the nearest RAL swatch.
    let redTerms = ColorLiteral.parse("#FF0000")?.searchTerms.lowercased() ?? ""
    let ralTerms = ColorLiteral.parse("RAL 3000")?.searchTerms.lowercased() ?? ""
    check("colour search terms",
          redTerms.contains("red") && redTerms.contains("color")
            && redTerms.contains("rgb(") && redTerms.contains("ral ")
            && ralTerms.contains("ral 3000") && ralTerms.contains("flame red"),
          "hex finds CSS name + nearest RAL · RAL keeps its name")

    // Foundation Models availability: printed, never treated as a failure —
    // the ask mode falls back to the byte filter when it is unavailable.
    switch SemanticRanker.availability {
    case .available:
        check("foundation models", true, "available (⌘F ask mode)")
    case .unavailable(let reason):
        check("foundation models", true, "unavailable: \(reason) (⌘F falls back to filter)")
    }

    try? FileManager.default.removeItem(at: fixtureRoot)

    // Update check: version ordering for GitHub release tags.
    check("update version compare",
          UpdateCheck.isNewer("v0.202.2", than: "0.201.0-rc3 (6)")
            && UpdateCheck.isNewer("0.201.0", than: "0.201.0-rc3")
            && UpdateCheck.isNewer("0.201.1-rc1", than: "0.201.0")
            && UpdateCheck.isNewer("0.201.0-rc10", than: "0.201.0-rc3")
            && !UpdateCheck.isNewer("v0.201.0-rc1", than: "0.201.0-rc3")
            && !UpdateCheck.isNewer("v0.201.0-rc3", than: "0.201.0-rc3 (6)")
            && !UpdateCheck.isNewer("garbage", than: "0.201.0-rc3"),
          "0.202.2 > rc3 · final > rc3 · rc10 > rc3 · rc1 < rc3")

    // Real focus, not synthesised keystrokes. Every face opens with its search
    // field focused, so typing filters immediately and commands use ⌘.
    let frontmostBefore = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost before: \(frontmostBefore)")
    for mode in [HUDModel.Mode.apps, .bookmarks, .copies] {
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
            // Every face shares the list height now; the window list scrolls.
            check("fixed height \(mode.rawValue)", geometry.panel.height == 581,
                  "\(Int(geometry.panel.height)) pt")
        }

        if let report = focusLater() {
            check("focus \(mode.rawValue)",
                  report.isKeyWindow && report.firstResponder.contains("Text"),
                  "search field focused: key=\(report.isKeyWindow) responder=\(report.firstResponder)")
        } else {
            check("focus \(mode.rawValue)", false, "panel missing")
        }

        // Bare letters type straight into the filter and never switch faces.
        hud.resetSearchForTests()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let modeBeforeTyping = hud.model.mode
        hud.performTestKeys(["z", "u"])
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))
        let typed = hud.searchState()
        check("typing straight away \(mode.rawValue)",
              typed.focused && typed.text == "zu" && hud.model.mode == modeBeforeTyping,
              "text=\(typed.text.debugDescription) mode=\(hud.model.mode.rawValue)")

        // With text in the field backspace edits it.
        hud.performTestKeys(["backspace"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        let edited = hud.searchState()
        check("backspace edits \(mode.rawValue)",
              edited.focused && edited.text == "z",
              "focused=\(edited.focused) text=\(edited.text.debugDescription)")

        // The second press empties the field and leaves it focused for typing.
        hud.performTestKeys(["backspace"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        let cleared = hud.searchState()
        check("backspace clears \(mode.rawValue)",
              cleared.focused && cleared.text.isEmpty,
              "focused=\(cleared.focused) text=\(cleared.text.debugDescription)")

        let modeBeforeTab = hud.model.mode
        hud.performTestKeys(["tab"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        check("tab cycles face \(mode.rawValue)",
              hud.model.mode != modeBeforeTab && hud.searchState().focused,
              "face now \(hud.model.mode.rawValue), search focused=\(hud.searchState().focused)")

        let modeBeforeArrow = hud.model.mode
        hud.performTestKeys(["right"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        check("arrow cycles face \(mode.rawValue)",
              hud.model.mode != modeBeforeArrow && hud.searchState().focused,
              "face now \(hud.model.mode.rawValue)")

        hud.hide(restoringFocus: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    // The faces answer to ⌘A/⌘B/⌘C; bare letters just type. ⌘C opens Copy
    // History from Apps; on the list faces it copies.
    hud.show(mode: .apps)
    RunLoop.main.run(until: Date().addingTimeInterval(1.0))
    for (token, expected) in [("cmd-b", HUDModel.Mode.bookmarks), ("cmd-a", .apps),
                              ("cmd-h", .copies), ("cmd-a", .apps)] {
        hud.performTestKeys([token])
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        check("command \(token) selects \(expected.rawValue)",
              hud.model.mode == expected && hud.searchState().focused,
              "face \(hud.model.mode.rawValue), search focused=\(hud.searchState().focused)")
    }
    hud.hide(restoringFocus: true)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let frontmostAfter = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    print("· frontmost after: \(frontmostAfter)")

    // Terminal line: scripts/smoke.sh waits for it, because `open -n` returns
    // long before the app has finished its checks.
    print("· selftest finished (failures: \(failures))")
    return failures == 0
}

let arguments = CommandLine.arguments

if arguments.contains("--version") {
    print("Apoché 0.201.0-rc5 (9)")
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

// QA hook for Ask AI: runs the same literal-match + expansion + ranking path as
// Copy History against the real file and prints indices only (never entry text),
// so "why didn't it find X" is answerable in one command.
if let prompt = argumentValue("--ask-probe", in: arguments) {
    Task { @MainActor in
        let store = CopyHistoryStore()
        store.load()
        let rows = store.rows
        let tokens = AskQuery.tokens(prompt)
        func positions(of ids: [String]) -> [Int] {
            ids.compactMap { id in rows.firstIndex { $0.id == id } }
        }
        do {
            var matched = rows.filter { AskQuery.matchesBytes($0.searchBytes, tokens: tokens) }
            var keywords: [String] = []
            if matched.isEmpty {
                keywords = try await SemanticRanker.shared.expand(prompt: prompt)
                if !keywords.isEmpty {
                    matched = rows.filter { AskQuery.matchesBytes($0.searchBytes, tokens: keywords) }
                }
            }
            let pinned = rows.filter { $0.entry.pinned }
            let rest = rows.filter { !$0.entry.pinned }
            var seen = Set<String>()
            var ordered: [CopyRow] = []
            for row in matched + pinned + rest where seen.insert(row.id).inserted {
                ordered.append(row)
                if ordered.count >= 40 { break }
            }
            let highlight = keywords + tokens
            let candidates = ordered.map { row in
                (row.id, AskQuery.snippet(of: row.text, limit: 220, keywords: highlight))
            }
            let indices = try await SemanticRanker.shared.rank(
                prompt: prompt,
                candidates: candidates.map(\.1),
                keywords: keywords
            )
            var ranked = indices.compactMap { index in
                candidates.indices.contains(index) ? candidates[index].0 : nil
            }
            for row in matched where !ranked.contains(row.id) {
                ranked.append(row.id)
            }
            print("prompt: \(prompt)")
            print("tokens: \(tokens.joined(separator: " "))")
            print("keywords: \(keywords.joined(separator: " "))")
            print("entries: \(rows.count) · lexical matches: \(matched.count) \(positions(of: matched.map(\.id)))")
            print("candidates: \(candidates.count) · model indices: \(indices.map { $0 + 1 })")
            print("result positions: \(positions(of: ranked))")
        } catch {
            print("ask-probe failed: \(error.localizedDescription)")
        }
        exit(0)
    }
    RunLoop.main.run()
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
    guard let mode = HUDModel.Mode.stored(raw) else {
        FileHandle.standardError.write(Data("Unknown mode '\(raw)'; use apps|bookmarks|paths|copies\n".utf8))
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
