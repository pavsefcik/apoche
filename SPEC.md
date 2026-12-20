# Apoché — product + build spec

Single source of truth for the merge of **Alt Right** (`/Users/pavel/Code/alt-right`) and
**ArchiHUD** (`/Users/pavel/Code/archihud`) into one macOS menu-bar HUD app.

Read this file before touching code. When this file and a prompt disagree, this file wins;
when this file is silent, the two source repos are the reference.

---

## 0. Non-negotiables

| | |
| --- | --- |
| Display name | **Apoché** (accent kept in every user-visible string) |
| Version | **0.201.0-rc3** (`CFBundleShortVersionString`), build 6 |
| Deployment floor | **macOS 26.0** (`-target arm64-apple-macos26.0`) |
| Build | `swiftc` + scripts only — **no `.xcodeproj`, no `xcodebuild`** |
| Swift language mode | `-swift-version 5` (ports 9k lines of existing code; do not migrate to 6 now) |
| App kind | `LSUIElement`, menu-bar only, no Dock icon |
| Bundle ID | `com.pavel.apoche` |
| URL scheme | `apoche://` |
| Signing identity | `Apoche Local Signing` (self-signed, repo-local keychain) |
| Data dir | `~/Library/Application Support/Apoché/` |
| One HUD | exactly one panel implementation; no `NSPopover` |

---

## 1. Repo layout

```
apoche/
  SPEC.md
  README.md
  Sources/
    main.swift
    AppDelegate.swift
    HUD/HUDPanel.swift  HUDController.swift  HUDModel.swift  HUDView.swift  HUDFooter.swift
    HUD/AppsView.swift  AppsPanelModel.swift  BookmarksView.swift  PathsView.swift  CopiesView.swift
    Bookmarks/…        (ported from alt-right/AltRight/Bookmarks)
    QuickPanel/…       (ported face views; popover-specific code removed)
    Finder/…           (GlobalHotKeys, FinderActuator, NewFile, Permissions, Support)
    Archicad/…         (Archicad, ProcessMemory, TitleCache, KeyTap)
    Settings/…         (Settings, SettingsWindow, onboarding)
  Resources/
    AppIcon.icns  Info.plist  en.lproj/Localizable.strings  icon-preview.png
  scripts/
    gen_icon.swift  setup-signing.sh  smoke.sh
  build.sh  install.sh
  build/  signing/   (gitignored)
```

---

## 2. Build + install

`build.sh`
1. `swiftc -O -swift-version 5 -target arm64-apple-macos26.0 -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement $(find Sources -name '*.swift') -o build/Apoché.app/Contents/MacOS/Apoche` (no globstar — macOS bash 3.2)
2. write `Info.plist` (literal values, no `$(VAR)`), copy `AppIcon.icns`, `en.lproj`
3. `codesign --force --sign <identity>` the app
4. fail loudly on any error; print the resulting path

There is no embedded appex: the Finder extension was removed when New File moved into the HUD.

`install.sh`: build → quit running copy → unregister any old Finder extension → `ditto` to
`/Applications/Apoché.app` → remove other copies of the bundle id → `lsregister -f` the app →
relaunch.

`scripts/setup-signing.sh`: create `signing/Apoche.keychain-db` + self-signed codesigning cert.
**Known trap:** macOS `/usr/bin/openssl` is LibreSSL and has no `pkcs12 -legacy`. Use
`/opt/homebrew/opt/openssl@3/bin/openssl` when present, and only then pass `-legacy`.

`.gitignore`: `build/`, `signing/`, `*.xcuserstate`, `.DS_Store`.

---

## 3. The HUD

One `NSPanel`, always the same object:

```swift
styleMask: [.borderless, .nonactivatingPanel]
level: .floating
collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
isOpaque = false; backgroundColor = .clear; hasShadow = true
hidesOnDeactivate = false; animationBehavior = .utilityWindow
```

SwiftUI root over `VisualEffect(material: .hudWindow, blending: .behindWindow)`,
`clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))`,
`strokeBorder(Color.white.opacity(0.12), lineWidth: 1)`.

Dimensions: **width is 640 for every face, fixed** — `HUDModel.width` is a constant and the
window is never grown to fit its content, so a face or the inline editor can neither widen it
nor knock it off centre. The SwiftUI root is framed to that width, so the content has to fit it.
Height is the same for every face: **43 + 1 + 480 + 57 = 581**. The Apps face scrolls its
window list instead of growing the panel with each row, exactly like the three list faces.
Panel re-centres on the screen under the pointer, from the size actually applied. The size is applied in one step and
**never animated**: interpolating the window while the SwiftUI tree re-lays out was read as the
layout jumping on every face switch. `show()` sizes the panel before it is ordered in.

```
┌────────────────────────────────────────────────────────────────┐
│ ⧉ Apoché                          5 windows    ⌘⌥A   ⚙        │ 43 pt
├────────────────────────────────────────────────────────────────┤
│ content                                                        │
├────────────────────────────────────────────────────────────────┤
│ ← → Switch  ↩ Select  ⌘1–9 Direct  esc Close  ⌘N New File   …   ⌥⌘C Copy Path in Finder │ 26 pt
│ ⌘A Apps  ⌘B Bookmarks  ⌘C Copy History  … ⌘M Merge All Finder Windows │ 26 pt
│                                                                │ 5 pt inset
└────────────────────────────────────────────────────────────────┘
```

Header: stack glyph 12 pt semibold secondary, "Apoché" 13 pt semibold, trailing context text
11 pt secondary (`n windows` / result count), `⌘⌥A` 11 pt rounded tertiary, gear button.

The footer is **two rows**, no third. Both use one alignment rule: a keycap in a fixed 34 pt
column, then a label, centred in a 26 pt row; `HUDFooter.height` is two of those rows plus
`HUDFooter.bottomInset` (5 pt of breathing room under the last row) = 57. Nothing may be
inserted below the rows: the inset is part of the height the window is sized from.

- **Row 1** is hints from the left — `← → Switch`, `↩ Select`, `⌘1–9 Direct`, `esc Close`,
  `⌘N New File` — with `⌥⌘C Copy Path in Finder` always right-aligned.
  `⌘F Ask AI` is *not* here: like `⌘R Reload` on the Apps face it lives right-aligned in the
  action bar of the faces that own it (Bookmarks, Copy History).
  `⌘R Reload` is *not* in this row: it is a command of the Apps face and lives in that face's
  action bar, which keeps one row of the same width for all four faces.
  `← →` switch faces while the filter is empty; with text in the field they move the caret.
  It is the one entry the HUD does not run (Finder's own command, listed for reference, never
  registered), so the margin is where it belongs rather than in the run of commands.
- **Row 2** is buttons: the four faces (`⌘A ⌘B ⌘P ⌘C`), then right-aligned `⌘M` Merge All
  Finder Windows — a HUD command, so next to the faces because it acts on what they list. No
  Save key: `⌘S` lives in the action bar of the two faces that use it, and the active face
  lights its letter in the accent colour.
- The 640 pt width is a hard budget. 34 pt keycaps and 6 pt row spacing are what fit both rows
  at full size: row 1 ≈ 640 pt (five hints plus the Finder note), row 2 ≈ 617 pt
  (`Merge All Finder Windows`). Labels carry `minimumScaleFactor(0.85)` as a net for longer
  localisations, not as the default look.
- `⇧⌘G Go to Folder` is not in the footer: it is Finder's, and it has no row to live in.

`HUDFooter.height` is the single source for the footer's height — `HUDModel.panelHeight` adds it.

### Modes

```swift
enum Mode: String, CaseIterable { case apps, bookmarks, copies } // letters A, B, H
```

`lastMode` in `UserDefaults` key `apoche.hudMode`; restored on the next `⌘⌥A`.
The first face used to be stored as `archicad`; that value is read back as `.apps`.
The Apps face always exists, so no face can fall back to another.

### Keys

The panel is a **search field from the moment it opens**: every face focuses its filter on
show and on face switch. Bare letters, digits and space therefore type straight into the
filter; no leader key is needed and none exists. Every HUD command carries `⌘`, so it can
never collide with typing.

A key the HUD consumes is swallowed by the local key monitor; a key it lets through reaches
the responder chain (the focused search field edits its text). The empty-field backspace is
consumed so it cannot beep, and `esc` steps back one level at a time.

| Key | Action |
| --- | --- |
| `⌘⌥A` (global) | open HUD / close if open |
| typing | filters the current face immediately (bare letters, digits and space are text) |
| `⌘A` `⌘B` `⌘H` | faces: Apps, Bookmarks (unified saved paths), Copy History (`⌘C` always copies the selected row on Bookmarks and Copy History) |
| `⌘S` | add from Finder on Bookmarks — creates a pinned bookmark (§5) |
| `⌘P` | pin/unpin selected row on Bookmarks and Copy History |
| `⌘D` | add/edit description on both list faces — bookmark editor (focus description) on Bookmarks; copy editor (text + description) on Copy History |
| `⌘⌫` | delete selected row immediately on Bookmarks and Copy History (except inside text fields) |
| `⌘↩` | save in bookmark editor; Tab/⇧Tab cycles Path → Title → Description → Path |
| `⌘F` | arm Foundation Models ranking in the search box — Bookmarks and Copy History; toggles off on a second press, `esc`, or `⌫` on an empty field |
| `⌘M` | merge Finders |
| `⌘1…⌘9` | pick row n and open it |
| `⌘N` | New File — choose Markdown / plain text / rich text / CSV, write it in Finder's folder |
| `⌘R` | reload the window list — Apps face only |
| `⇥` / `⇧⇥` | next / previous face |
| `↑ ↓` / `fn`-arrows | move selection |
| `← →` | previous / next face while the filter is empty; with text they move the caret |
| `⌫` | delete a character; an empty field disarms ask mode, else consumes the key |
| `↩` | open / switch / commit |
| `⌘,` | open Settings |
| `⌥⌘C` | Copy Path in Finder — Finder's own Copy as Pathname, listed only |
| `⇧⌘G` | Go to Path in Finder — Finder's own, listed only |
| `esc` | inline editor cancel, else delete-mode end, else disarm ask mode, else clear search if non-empty, else close HUD |

`⌘A…⌘C`, `⌘S`, `⌘R`, `⌘N`, `⌘M`, `⌘1…⌘9`, `⇥` and `⌘,` are intercepted by the local key
monitor, so they work while the search field has focus. `⌘1…⌘4` are direct-row keys, not a
hidden face alternate: the faces answer to `⌘A/⌘B/⌘P/⌘C`, `⇥` and the arrows. The HUD runs
exactly one Finder command of its own (`⌘M`, Merge All Finders); `⌥⌘C` and `⇧⌘G` are Finder's,
shown in the footer but neither registered globally nor run from the panel. The only global
combination Apoché registers is `⌘⌥A`.

`⌘N` opens a four-format picker floating just above the footer's `⌘N New File` hint (centred on
it): `↑`/`↓` move the selection, `↩` creates the highlighted format, `M`/`P`/`R`/`C` or `1–4`
pick one directly, a click picks one, and `esc` — or any other key — dismisses it without
creating anything.

### Behaviour

- The header's gear closes the HUD first and then opens Settings on its own: the panel is a
  launcher, not a window Settings is stacked on top of.
- Closing: `esc`, `⌘⌥A`, a click outside, switching to another app, or Spotlight appearing
  (reuse alt-right's `SpotlightDetector` logic).
- Reopening restores focus to the previous app on close (alt-right behaviour).
- The HUD is frontmost but does not steal permanent focus: `panel.makeKeyAndOrderFront` +
  `NSApp.activate(ignoringOtherApps: true)` only while open.
- While the HUD is open, ArchiHUD's `SearchKeyTap` is suspended (same as the original).

---

## 4. The four faces

Ported from alt-right, re-skinned (`hudWindow` material, no `.windowBackgroundColor` slab,
no popover chrome). Feature set is unchanged from today's Alt Right panel; the footer's
mode-nav buttons are replaced by the HUD mode bar, so drop `ModeNavButtons`.

**Every list row starts with its 1–9 shortcut** (`RowBadge`): a 22 pt circle, SF rounded
semibold 11 — the same token the Apps face always had — drawn in the slot the row's icon
used to fill. The icons are gone at rest; the number answers "which key opens this?". **Under
the pointer the badge swaps to the row's icon** (folder/file/globe/net for bookmarks, the clock
for paths, the document — or a palette for a copied colour — for copies), so "what is this?"
is still one hover away without a permanent column. Above the ninth row the slot is kept but
left empty, so the numbers stop exactly where the keys do and every row's text still starts at
the same x. In the Bookmarks face's delete mode the checkbox owns that slot instead.

The number is the row's position in the **visible** list — the same array `selectAndCommit`
reads — so "3" is the third row on screen with whatever filter and sort are active. A copied
colour puts its swatch at the opposite edge (right), since the left one belongs to the number.
The Apps face adds the owning application's icon between the number and the text: on a list that
mixes every app, the icon is the fastest reading, and it never swaps away on hover.

1. **Bookmarks** — search, sort (relevance/name/recent), pin, inline add/edit/delete
   multi-select, open. Port `QuickPanelModel` + `BookmarkStore` + `BookmarkEditorView` +
   `BookmarkRanker` unchanged, minus popover plumbing.
2. **Copy History** — `CopyHistoryStore` + `CopiesPanelModel` + `CopiesView`.
   Recently Added (default) / Relevance / Name sort, colour/NCS/RAL swatches,
   tooltips, `⌘S` **Add as Bookmark** first in the action bar (path-like copies,
   pinned), `⌘C` copy, `⌘D` opens the copy editor (`CopyEditorView`: edit copied
   text + description, `⌘↩` saves, Tab switches fields), `⌘⌫` delete,
   `⌘F` ask, `⌘P` pin; pin/unpin sits in a fixed trailing slot with `⌘P` beside
   it on hover; right-click repeats relevant actions with native right-aligned
   shortcuts; no Clear All button (Settings only).
3. **Bookmarks** — the merged saved-paths face (`BookmarkStore` +
   `BookmarksPanelModel` + `BookmarksView`): auto-copied paths (unpinned, cap
   250) plus curated bookmarks (pinned, unbounded); search/`⌘F` ask,
   Recently Added (default) / Relevance / Name sort, `⌘C` copy, `⌘D`
   description editor (`Save`/`Add Bookmark` labelled `⌘↩`, which saves),
   `⌘P` pin, `⌘⌫` delete, `⌘S` Save from Finder (pinned automatically, editing
   an existing auto-captured path in place if needed), `⌘↩` opens same
   window/tab behaviour as bookmarks always had, `⌥↩` other container, fixed
   trailing pin slot with `⌘P` on hover. Right-click repeats relevant actions
   with native right-aligned shortcuts (Open, Show in Finder, Open in Browser,
   Copy, Add/Edit description, Pin/Unpin, Delete).

**Pins.** Both history faces store `pinned` per entry (optional on decode, default
false so older files still load). Pinned rows are exempt from the count caps
(Path 250, Copy 200 unpinned entries), survive Clear All, keep their position when
the same entry is copied again, and still delete via the explicit Delete action.
The pin control is not in the action bar: it appears at the right of the row on
hover. The action bar slot carries Add description / Edit description instead
(`description` on both entries, optional on decode, trimmed, max 500 chars): the
action bar turns into a single text field (Return saves, esc cancels), the note
is shown in the row and searched by the plain filter and ask mode, and it is
preserved when the entry is copied again.

**Ask mode (⌘F).** Arms Foundation Models on the search box of the three list
faces (Bookmarks, Copy History). The prompt is never matched as bytes; `SemanticRanker` sends up to 40
candidates (pinned then newest, clipped to ~180–200 characters) to the on-device
`SystemLanguageModel` and asks for a `@Generable` list of candidate numbers,
ordered by relevance. Only the returned numbers select and order existing rows —
the model produces no text in the UI. `AskSession` is single-flight: typing waits
0.8 s after the last keystroke, only one request is ever in flight, prompts typed
while it runs coalesce into one pending request (newest wins), and a stale result
never replaces the list. `SemanticRanker` creates a fresh `LanguageModelSession`
per request (no transcript growth) behind an explicit busy gate (no
`concurrentRequests`), retries once after 0.4 s, and never runs on the `record()`
write path. If the model is unavailable or fails twice, the field shows a short
status note and falls back to the plain byte filter.

Recall is hybrid and deterministic: colour copies also search by derived terms
(`ColorLiteral.searchTerms`: standard label/name, other notations, nearest CSS
name, nearest RAL swatch, `color`/`colour`/`swatch`), so swatches are found
without the model. `AskQuery` tokenizes the prompt (English and
German stopwords dropped), searches the full entry text for literal token matches
(short tokens need word boundaries), and always includes those matches in the
candidate set and in the final result. When no literal match exists, the model
first expands the query into English keywords (`Vater` → `father`, `Sohn` → `son`);
those keywords are matched over the whole collection before ranking, so old and
long entries are reachable. Candidate snippets keep a window around the first
keyword hit (head + tail otherwise) instead of a fixed prefix. `--ask-probe
"<prompt>"` runs the same pipeline against `copy-history.json` and prints indices
only.
4. **Apps** — see §7: every open window, Archicad pinned on top.

Search field: focused on open for all four faces; the Apps face gets it when the list does.

---

## 5. `⌘S` — Bookmark

`⌘S` exists on exactly two faces: the ones that hold a path worth bookmarking. It opens the
inline `BookmarkEditorView` **inside the HUD** (does not close the HUD after save; returns to
the list with the new row selected and focused). Prefill:

| Face | Prefill |
| --- | --- |
| Bookmarks | Finder selection (only when the app before the HUD was Finder) → last picked path → clipboard path — the same as its `[⌘S] Add from Finder` button |
| Paths | the selected row's path — the same as its `[⌘S] Bookmark` button |

Apps and Copy History have **no** `⌘S`: the footer carries no key for it, and bookmarking a
copy stays the row's own Bookmark action. There, `s` is an ordinary character that types into
the focused search field.

Both faces draw the shortcut inside their action-bar button, with their own words — `[⌘S] Add
from Finder` and `[⌘S] Bookmark`, one shared `BookmarkActionLabel` and no `+` glyph — so the key
is discoverable exactly where it acts, and says what it does there, instead of in a footer row
that would have to mean four different things.

Reuse `BookmarkCoordinator.preferredNewBookmarkPath` instead of re-implementing the chain.

---

## 6. Menu bar

Both mouse buttons open the menu — a menu-bar app that hides its menu behind a right click is a
discovery problem, and the HUD is one item (or `⌘⌥A`) away.

```
Open the HUD / Hide the HUD        ⌥⌘A
────────────────────────────────────────
Settings…                           ⌘,
Check for Updates…
────────────────────────────────────────
Quit Apoché                         ⌘Q
```

Nothing else: the window list, the face shortcuts and "Permissions…" were removed.
Instances are the HUD's Apps face; permissions are a card in Settings and in onboarding.

The menu is `statusItem.menu` with `menuNeedsUpdate`, **not** `popUp(positioning:at:in:)`: the
manual popUp made macOS draw its chrome into the row the first item occupies, so "Open the HUD"
arrived as a bare chevron.

`Check for Updates…` reads the public GitHub releases list
(`api.github.com/repos/pavsefcik/apoche/releases`), picks the highest non-draft
version (prereleases ordered semver-style, `0.201.0-rc1` < `0.201.0`) and offers the release
page when it is newer. Network or parse failures say so; it never claims "up to date" without
an answer.

The icon is `square.stack.3d.up.fill` with `isTemplate = true` and **no** `SymbolConfiguration`:
ArchiHUD's status item used the bare symbol and let the menu bar size it, and the previous
`pointSize: 18, weight: .medium` override rendered visibly too large.

---

## 7. Apps face

A window switcher, not just an Archicad instance list. Archicad's instances stay pinned at the
top when the app runs; every other ordinary app's windows follow, frontmost first.

**Rows.** One row per window, grouped by app. Each row is `[1–9 badge] [app icon 20 pt] [title /
detail] [RAM]`; the detail line is `App · PID` (Archicad: workspace `·` PID), the RAM is the
owning app's total including helper processes, and the green dot marks the frontmost app.
Rows are 52 pt, radius 10, with the same selected fill and 3 pt leading bar as before. The list
scrolls inside the fixed 480 pt content height; the panel never grows with the row count.

**Order.** Archicad instances first, in the existing project-name order. Then apps by the
position of their frontmost window in the window-server list, and each app's windows in
z-order, so "the app you just left" sits near the top. Windows AX cannot see (another Space, a
hung app) come from `CGWindowListCopyWindowInfo`; their titles need Screen Recording, and
without it they read "Untitled window" or collapse to one row for the app.

**Discovery.** `AppWindows.scan()`: regular-activation apps except Apoché and helper bundles;
one window-server pass for z-order and cross-Space windows; then one `kAXWindows` read per app
with a **0.15 s** messaging timeout, standard windows preferred, at most 25 rows per app.
Archicad keeps `Archicad.instances()` and its palette-title filtering unchanged.

**Activation.** `AppWindows.activate`: unhide, activate with all windows, then after 0.30 s
raise the matching AX window (clear `AXMinimized`, `AXRaise`, set `AXMain`), falling back to the
app's largest window. Archicad still goes through `Archicad.activate(pid:)`, which raises its
document window.

**Refresh.** Scan on show, on switching to the face, and on `R`; the 2 s timer only re-reads
memory (`ProcessMemory.totals`), because scanning every app's windows that often is wasteful.
`R Reload` is a footer-style hint at the right of the face's 36 pt action bar, not in the
footer itself.

**Filter.** The search field at the top is focused on open, like the other three faces; matching is
case/diacritic-insensitive over app name, title and detail, with every query word required.

Empty states: "No windows open" + hint, "No matches" while filtering.

---

## 8. No Finder extension

There is **no** Finder Sync extension any more. New File is the HUD's `N`, which asks for a
format (Markdown, plain text, rich text, CSV) and writes into Finder's insertion folder through
the app. The Finder context menu carries no Apoché items, so nothing has to be enabled in
Login Items & Extensions for it.

**No** global Finder shortcut is registered: `⌥⌘C` (Copy Path, macOS's own Copy as Pathname)
and `⇧⌘G` are Finder's, and the footer only lists them. Registering `⌥⌘C` globally stole it from
every other app (Archicad has its own `⌥⌘C`) and was redundant — `PasteboardWatcher` already
records Finder's copy, so copy and path history stay complete without it. Merge stays the panel
command `⌘M`. `HotKeyValidation` still reserves `⌥⌘C` so Settings cannot hand it out.

`ShortcutConfig`/`ShortcutStore` now carry only Copy Path; `shortcuts.json` lives in
`~/Library/Application Support/Apoché/shortcuts.json`. The `apoche://` URL hosts the old
extension used stay handled for compatibility, but nothing registers them.

---

## 9. Data folder

`~/Library/Application Support/Apoché/` holds `bookmarks.json` (unified saved paths:
bookmarks + copied paths) and `copy-history.json`. On launch, a legacy `history.json` is
renamed to `path-history.json` once; then `SavedPathsMigration` removes obsolete
`shortcuts.json`, renames an rc5 `saved-paths.json` to `bookmarks.json`, or otherwise
merges legacy `bookmarks.json` and `path-history.json` into `bookmarks.json` once
(`path-history.json` is left in place; no backup copies are written). Curated bookmarks migrate pinned and keep
title/description/use counts; copied paths join unpinned (duplicates merge, bookmark fields
win, empty description filled); a decode error writes nothing and retries next launch.
Retention is by count only (no age expiry): 250 unpinned saved paths, 200 unpinned copies
(entries over 20 000 characters are rejected); pinned entries are exempt and unbounded.
Export/import is copying the folder out and back in; Settings exposes it as
**Reveal Data Folder (for Export/Import)**.

---

## 10. Permissions / onboarding

New bundle id + signature means fresh TCC. First launch shows one onboarding window listing
Accessibility (required: hotkey, AX titles, Finder selection), Screen Recording (optional:
project names on other Spaces), Automation → Finder, Launch at Login. Deep links to the exact
System Settings panes, live status ticks, "Continue" enabled once Accessibility is granted.
Reachable later from Settings (**Show Onboarding…**) and from the menu-bar menu's Settings item.

The same rows are rendered by onboarding and Settings (`PermissionRows`), so the two windows
cannot drift. Two rules that are not obvious and must not be "simplified" away:

| Rule | Why |
| --- | --- |
| The Accessibility row has a **runtime vocabulary table** (`PermissionCatalog`), not a build variant | macOS 26 calls the pane *Accessibility*, 27.0–27.2 *Device Control and Data Access*, 27.3+ *System & App Protection Override*; TCC service and every AX API are identical. One binary, version-resolved strings and deep links. |
| Only the row's button may pass `askUserIfNeeded: true` | The consent sheet is one-shot per (app, target) pair; a status tick would spend it, and a denial never asks again. `--selftest` is forbidden from prompting and asserts the `OSStatus` → state mapping instead. |

`AXIsProcessTrusted()` is one bit, but 27.3 can grant the override to a chosen subset of
apps: trust is true while AX reads on the unpicked apps fail with `.apiDisabled`.
`AccessibilityScope.probe()` therefore tests Finder and the frontmost other app directly and the
row shows **Limited** ("out of reach: Finder") instead of claiming a full grant.

**Measured on 27.3:** `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`
still lands directly on the renamed *System & App Protection Override* list, so one deep link
serves 26 and 27 alike. 27.3 adds `?Privacy_AccessibilityApps` for the scoped "Apps…" sub-pane
(`PermissionCatalog.accessibilityAppsSettingsURL`); the Limited row opens that one.

**Launch context decides what TCC reports.** Grants are attributed to the *responsible*
process, so the same binary read `accessibility not granted` when spawned by a terminal and
`granted` when launched through LaunchServices. `scripts/smoke.sh` therefore runs `--selftest`
through `open -n --stdout` and waits for the closing `selftest finished (failures: N)` line;
`--selftest` prints its parent so a surprising value can be interpreted correctly. Never trust
a permission line from a shell-spawned run.

---

## 11. CLI test hooks (required — used by `scripts/smoke.sh`)

| Flag | Effect |
| --- | --- |
| `--list` | print one line per running Archicad instance, exit 0 |
| `--version` | print `Apoché 0.201.0-rc3 (6)`, exit 0 |
| `--show <mode>` | launch, open the HUD in `apps\|bookmarks\|copies`, keep running (legacy `archicad` = `apps`, `paths` = `bookmarks`) |
| `--demo-rows <n>` | with `--show apps`: render `n` synthetic Archicad rows plus two app rows (layout QA only) |
| `--selftest` | must be run via LaunchServices for truthful permission values (see §10). print `ok`/`FAIL` per check (bundle, signature, data dir, hotkey registered, onboarding flag, AX trust, permission-pane vocabulary per OS version, accessibility scope, Screen Recording preflight, Automation → Finder state mapping, Login Item, legacy history rename fixtures, update version ordering), exit non-zero on failure. Never prompts for a permission. |
| `--reset-onboarding` | QA hook: clear `apoche.onboarded` so the next launch shows the first-run window; combine with `--selftest` to check the pending state |
| `--no-onboarding` | keep the first-run window out of `--show` / scripted launches |
| `--quit` | terminate a running instance |

`scripts/smoke.sh` = `build.sh` → `codesign --verify --deep --strict` → `--version` →
`--selftest` → `--show <each mode>` + `screencapture -x /tmp/apoche-<mode>.png` → summary.
Exit non-zero if any step fails. It must run unattended and be re-runnable.

---

## 12. Visual tokens

| Token | Value |
| --- | --- |
| Panel radius | 16 continuous |
| Hairline | `Color.white.opacity(0.12)` 1 pt |
| Row height | Apps 52, list rows as in alt-right |
| Row number | 22 pt circle, leading slot: `primary.opacity(0.07)` with a secondary digit, accent fill with a white digit when selected; blank (no circle) above 9; checkbox instead in Bookmarks delete mode; the row's icon (accent 16% tile, accent glyph) while the row is hovered; the Apps face adds the owning app's 20 pt icon after the number |
| Row shape | List rows: radius 7, 10 pt horizontal / 6 pt vertical insets, accent 22% fill plus a 3 pt leading bar (28 pt high, 3 pt inset). Apps rows: radius 10, 10 pt horizontal inset, 52 pt high, 20 pt app icon, same accent fill and 3 pt leading bar |
| Numbers | SF rounded semibold 11, 22×22 circle; every row's leading slot (Apps and the three list faces), blank above 9 |
| Header | 43 pt, title 13 semibold, meta 11 secondary |
| Footer | 2 × 26 pt rows + 5 pt bottom inset (57), 10.5 pt labels, key caps 10 semibold rounded on `primary.opacity(0.08)`, radius 4, 34 pt keycap column |
| Accent | system accent; frontmost app's dot = green |

No new colours, gradients, or decorative chrome. The HUD must read as one app, not four tabs
glued together.

---

## 13. Icon

- **Menu bar:** `square.stack.3d.up.fill`, 18 pt `.medium`, template.
- **App icon** (`scripts/gen_icon.swift` → `AppIcon.icns`, 1024 px source):
  off-white `#FAFAFA` squircle tile (824 px, ~185 px radius, subtle 1 px rim and soft
  contact shadow, Vorssaint-like), solid **black** three-layer stack glyph centred at ~560 px,
  no gradient, no colour. Must look right on light and dark desktops.

---

## 14. Definition of done

1. `./build.sh` from a clean clone → signed app, no warnings that matter, no Xcode.
2. `./scripts/smoke.sh` green, screenshots of all four faces.
3. `⌘⌥A` opens the HUD above a full-screen app on another Space; `esc` closes.
4. All four faces work with the owner's real data (bookmarks, ~19 KB of copies).
5. `⌘S` saves a bookmark from each face.
6. New File works from `/Applications/Apoché.app` through `⌘N`, in all four formats.
7. `⌥⌘B`, `⇧⌥⌘B`, `⌃⌘H`, `⌃⌘C` no longer registered; `⌘⌥A` is.
8. `/Applications/Alt Right.app` and `/Applications/ArchiHUD.app` gone, Apoché running,
   Alt Right data folder intact for rollback.
