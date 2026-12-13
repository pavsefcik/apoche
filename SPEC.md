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
| Version | **0.2.2** (`CFBundleShortVersionString`), build 4 |
| Deployment floor | **macOS 26.0** (`-target arm64-apple-macos26.0`) |
| Build | `swiftc` + scripts only — **no `.xcodeproj`, no `xcodebuild`** |
| Swift language mode | `-swift-version 5` (ports 9k lines of existing code; do not migrate to 6 now) |
| App kind | `LSUIElement`, menu-bar only, no Dock icon |
| Bundle IDs | app `com.pavel.apoche` · extension `com.pavel.apoche.FinderSync` |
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
    HUD/ArchicadView.swift  BookmarksView.swift  PathsView.swift  CopiesView.swift
    Bookmarks/…        (ported from alt-right/AltRight/Bookmarks)
    QuickPanel/…       (ported face views; popover-specific code removed)
    Finder/…           (GlobalHotKeys, FinderActuator, NewFile, Permissions, Support)
    Archicad/…         (Archicad, ProcessMemory, TitleCache, KeyTap)
    Settings/…         (Settings, SettingsWindow, onboarding)
  Extension/
    FinderSync.swift  Info.plist  FinderSync.entitlements
  Resources/
    AppIcon.icns  Info.plist  en.lproj/Localizable.strings  icon-preview.png
  scripts/
    gen_icon.swift  setup-signing.sh  smoke.sh  migrate.sh
  build.sh  install.sh
  build/  signing/   (gitignored)
```

---

## 2. Build + install

`build.sh`
1. `swiftc -O -swift-version 5 -target arm64-apple-macos26.0 -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement $(find Sources -name '*.swift') -o build/Apoché.app/Contents/MacOS/Apoche` (no globstar — macOS bash 3.2)
2. compile the extension with `-application-extension -module-name ApocheFinderSync -framework FinderSync -framework Carbon -Xlinker -e -Xlinker _NSExtensionMain` into `build/Apoché.app/Contents/PlugIns/FinderSync.appex/Contents/MacOS/FinderSync`. **The module must not be called `FinderSync`** — it self-imports and hides `FIFinderSync`.
3. write both `Info.plist`s (literal values, no `$(VAR)`), copy `AppIcon.icns`, `en.lproj`
4. sign **inside-out**: `codesign --force --sign <identity> --entitlements Extension/FinderSync.entitlements` on the `.appex`, then on the `.app`
5. fail loudly on any error; print the resulting paths

Compiled into both targets: `NewFileType.swift`, `ShortcutConfig.swift`, `Shared/FinderMenu.swift`.
`FinderAction.swift` is app-only: it references `AppDelegate.urlScheme`, which the extension does not
have. The appex is sandboxed and cannot read `shortcuts.json`, so the distributed-notification cache
in `ShortcutConfig` is load-bearing — keep it.

`install.sh`: build → quit running copy → `ditto` to `/Applications/Apoché.app` → remove other
copies of the bundle id → `pluginkit -a …/FinderSync.appex` + `pluginkit -e use -i
com.pavel.apoche.FinderSync` → `lsregister -f` the app → relaunch.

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
Heights: Archicad **43 + 1 + (15 + 56·n) + 83**, the other faces **43 + 1 + 480 + 83**.
Panel re-centres on the screen under the pointer, from the size actually applied. The size is applied in one step and
**never animated**: interpolating the window while the SwiftUI tree re-lays out was read as the
layout jumping on every face switch. `show()` sizes the panel before it is ordered in.

```
┌────────────────────────────────────────────────────────────────┐
│ ⧉ Apoché                          4 instances   ⌘⌥A   ⚙        │ 43 pt
├────────────────────────────────────────────────────────────────┤
│ content                                                        │
├────────────────────────────────────────────────────────────────┤
│ ↑↓ Move  space Search  ↩ Select  1–9 Direct  esc Close  R Reload   …   ⌥⌘C Copy Path in Finder │ 26 pt
│ A ArchiCAD  B Bookmarks  P Path History  C Copy History  … M Merge All Finder Windows │ 26 pt
│                                                                │ 5 pt inset
└────────────────────────────────────────────────────────────────┘
```

Header: stack glyph 12 pt semibold secondary, "Apoché" 13 pt semibold, trailing context text
11 pt secondary (`n instances` / result count), `⌘⌥A` 11 pt rounded tertiary, gear button.

The footer is **two rows**, no third. Both use one alignment rule: a keycap in a fixed 34 pt
column, then a label, centred in a 26 pt row; `HUDFooter.height` is two of those rows plus
`HUDFooter.bottomInset` (5 pt of breathing room under the last row) = 57. Nothing may be
inserted below the rows: the inset is part of the height the window is sized from.

- **Row 1** is hints from the left — `↑↓ Move`, `space Search`, `↩ Select`, `1–9 Direct`,
  `esc Close`, and `R Reload` after them on the Archicad face — with `⌥⌘C Copy Path in Finder`
  always right-aligned.
  `← →` change face at rest but are **not** in the footer: the row has two edges and the Finder
  note owns one. (They are documented in §3 Keys; inside the field they move the caret.)
  It is the one entry the HUD does not run (Finder's own command, listed for reference, never
  registered), so the margin is where it belongs rather than in the run of commands.
- **Row 2** is buttons: the four faces, then right-aligned `M` Merge All Finder Windows — a HUD
  command, so next to the faces because it acts on what they list. No Save key: `S` lives in the
  action bar of the two faces that use it, and the active face lights its letter in the accent
  colour.
- The 640 pt width is a hard budget. 34 pt keycaps and 6 pt row spacing are what fit both rows
  at full size: row 1 ≈ 630 pt on the Archicad face (six hints plus the Finder note), row 2
  ≈ 617 pt (`Merge All Finder Windows`). Labels carry `minimumScaleFactor(0.85)` as a net for
  longer localisations, not as the default look.
- `⇧⌘G Go to Folder` is not in the footer: it is Finder's, and it has no row to live in.

`HUDFooter.height` is the single source for the footer's height — `HUDModel.panelHeight` adds it.

### Modes

```swift
enum Mode: String, CaseIterable { case archicad, bookmarks, paths, copies }
```

`lastMode` in `UserDefaults` key `apoche.hudMode`; restored on the next `⌘⌥A`.
If `lastMode == .archicad` and Archicad is not installed → fall back to `.bookmarks`.

### Keys

The panel is a list at rest and a search field only after `space` (or `⌘F`, or a click) arms
it. That is what lets bare letters be commands without eating a keystroke: nothing is typed
until the field is armed, and switching faces never deletes what you typed.

Arming and leaving search mode are **silent**: a key that the HUD consumes is swallowed by the
local key monitor, and one it lets through must be handled by the responder chain — an
unhandled `keyDown` is what AppKit answers with the alert sound. Hence `space` and the arming
letter are consumed (and the letter re-delivered to the field once it owns the keyboard),
backspace at rest is consumed, and `⌫` from an empty field disarms in **one** press.

| Key | Action |
| --- | --- |
| `⌘⌥A` (global) | open HUD / close if open |
| `space` / `⌘F` | arm the search field (nothing is typed; a click on the field arms it too) |
| `A` `B` `P` `C` | faces, only while the field is not armed |
| `S` | save bookmark — only on the Bookmarks and Path History faces (§5) |
| `M` `1–9` | merge Finders, pick row n |
| `R` | reload the instance list — Archicad face only |
| `↑ ↓` / `fn`-arrows | move selection |
| `← →` | previous / next face at rest (inside the search field they move the caret) |
| `← →` | previous / next face at rest; caret inside the field |
| `⌘1…⌘4`, `⇥` / `⇧⇥` | switch face (like a Settings tab), in either mode |
| `⌫` | from an empty field, leave search mode; with text, delete a character |
| `↩` | open / switch / commit |
| `⌘C` | copy the selected path, staying in the panel |
| `⌘S` | Save as Bookmark (§5) |
| `⌘R` | reload the current face |
| `⌥⌘C` | Copy Path in Finder — Finder's own Copy as Pathname, listed only |
| `⇧⌘G` | Go to Path in Finder — Finder's own, listed only |
| `⌃⌘M` | Merge All Finders |
| `esc` | inline editor cancel, else delete-mode end, else clear search if non-empty, else leave search mode, else close HUD |

`⌘1…⌘4`, `⇥` and `⌘R`/`⌘S` are intercepted by the local key monitor, so they work while the
search field has focus. The HUD runs exactly one Finder command of its own (`M`, Merge All
Finders); `⌥⌘C` and `⇧⌘G` are Finder's, shown in the footer but neither registered globally nor
run from the panel. The only global combination Apoché registers is `⌘⌥A`.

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
semibold 11 — the same token the Archicad face always had — drawn in the slot the row's icon
used to fill. The icons are gone at rest; the number answers "which key opens this?". **Under
the pointer the badge swaps to the row's icon** (folder/file/globe/net for bookmarks, the clock
for paths, the document — or a palette for a copied colour — for copies), so "what is this?"
is still one hover away without a permanent column. Above the ninth row the slot is kept but
left empty, so the numbers stop exactly where the keys do and every row's text still starts at
the same x. In the Bookmarks face's delete mode the checkbox owns that slot instead.

The number is the row's position in the **visible** list — the same array `selectAndCommit`
reads — so "3" is the third row on screen with whatever filter and sort are active. A copied
colour puts its swatch at the opposite edge (right), since the left one belongs to the number.

1. **Bookmarks** — search, sort (relevance/name/recent), pin, inline add/edit/delete
   multi-select, open. Port `QuickPanelModel` + `BookmarkStore` + `BookmarkEditorView` +
   `BookmarkRanker` unchanged, minus popover plumbing.
2. **Path History** — `HistoryStore` + `HistoryPanelModel` + `HistoryPanelView`.
   Filter, Copy, Open, `[S] Bookmark`, Delete, Clear All.
3. **Copy History** — `CopyHistoryStore` + `CopyHistoryPanelModel` + `CopyHistoryPanelView`.
   Colour/NCS/RAL swatches, tooltips, right-click actions.
4. **ArchiCAD** — see §7.

Search field: focused on open for faces 1–3; not present on the Archicad face.

---

## 5. `S` — Bookmark

`S` exists on exactly two faces: the ones that hold a path worth bookmarking. It opens the
inline `BookmarkEditorView` **inside the HUD** (does not close the HUD after save; returns to
the list with the new row selected and focused). Prefill:

| Face | Prefill |
| --- | --- |
| Bookmarks | Finder selection (only when the app before the HUD was Finder) → last picked path → clipboard path — the same as its `[S] Add from Finder` button |
| Paths | the selected row's path — the same as its `[S] Bookmark` button |

Archicad and Copy History have **no** `S`: the footer carries no key for it, and bookmarking a
copy stays the row's own Bookmark action. There, `s` is an ordinary character that arms the
search.

Both faces draw the shortcut inside their action-bar button, with their own words — `[S] Add
from Finder` and `[S] Bookmark`, one shared `BookmarkActionLabel` and no `+` glyph — so the key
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

Nothing else: the Archicad instance list, the face shortcuts and "Permissions…" were removed.
Instances are the HUD's Archicad face; permissions are a card in Settings and in onboarding.

The menu is `statusItem.menu` with `menuNeedsUpdate`, **not** `popUp(positioning:at:in:)`: the
manual popUp made macOS draw its chrome into the row the first item occupies, so "Open the HUD"
arrived as a bare chevron.

`Check for Updates…` reads an optional `ApocheUpdateFeedURL` from Info.plist
(`{"version": "…", "url": "…"}`). Without that key it says so — it never claims "up to date"
against a feed that does not exist.

The icon is `square.stack.3d.up.fill` with `isTemplate = true` and **no** `SymbolConfiguration`:
ArchiHUD's status item used the bare symbol and let the menu bar size it, and the previous
`pointSize: 18, weight: .medium` override rendered visibly too large.

---

## 7. Archicad face

Port `Sources/Archicad.swift`, `ProcessMemory.swift`, `TitleCache.swift` from ArchiHUD
essentially unchanged: discovery by `com.graphisoft.archicad*` / name contains "archicad",
AX window titles excluding palette titles, cross-Space `TitleCache`, optional Screen Recording
for other Spaces, RAM totals including helper processes, 2 s refresh while the HUD is open,
activation that raises the document window.

`Archicad.isInstalled` = an Archicad `.app` exists on disk (LaunchServices query for
`com.graphisoft.archicad*`, or `/Applications` scan). This — not "is running" — decides whether
the face exists at all: `HUDModel.archicadAvailable` is `archicadInstalled || demoRows != nil`,
and it gates the footer button, the bare letter `A`, `⌘1`, the Tab/arrow cycle and `⌘1`'s
number. The numbers do not shift without it (`⌘2` is Bookmarks with or without Archicad), and
`⌘1` is swallowed rather than beeping. The installed check runs once at launch, so installing
Archicad while Apoché runs takes effect on the next launch.

Empty state: "No running Archicad instance" + hint, as in ArchiHUD.

---

## 8. Finder extension

Keep alt-right's Finder Sync: context menu, New File, Copy Path, Paste Path, Merge All Windows,
Connect to Server. Renames: module `ApocheFinderSync`, `NSExtensionPrincipalClass`
`ApocheFinderSync.FinderSync`, display name "Apoché", notification names `com.pavel.apoche.*`,
URL scheme `apoche`, URL host names rebased. The extension bundles its own `Localized.swift`
(two `L` symbols cannot share one module).

**No** global Finder shortcut is registered: `⌥⌘C` (Copy Path, macOS's own Copy as Pathname)
and `⇧⌘G` are Finder's, and the footer only lists them. Registering `⌥⌘C` globally stole it from
every other app (Archicad has its own `⌥⌘C`) and was redundant — `PasteboardWatcher` already
records Finder's copy, so copy and path history stay complete without it. Merge stays the panel
command `M`.

`ShortcutConfig`/`ShortcutStore` now carry only Copy Path; `shortcuts.json`
moves to `~/Library/Application Support/Apoché/shortcuts.json`.

---

## 9. Migration (first launch, idempotent)

Copy — never move — from `~/Library/Application Support/Alt Right/`:
`bookmarks.json`, `history.json`, `copy-history.json` → `…/Apoché/`. Skip existing targets.
Import `quickPanelMode` → `apoche.hudMode` and `lastPickedPath` from the `com.pavel.altright`
defaults domain, then set `apoche.migrated = true`. Alt Right's folder stays untouched.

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
`AccessibilityScope.probe()` therefore tests Finder and Archicad directly and the row shows
**Limited** ("out of reach: Finder") instead of claiming a full grant.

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
| `--version` | print `Apoché 0.2.2 (4)`, exit 0 |
| `--show <mode>` | implemented from M1 on. launch, open the HUD in `archicad\|bookmarks\|paths\|copies`, keep running |
| `--demo-rows <n>` | with `--show archicad`: render `n` synthetic instances (layout QA only) |
| `--menu-selftest` | print every Finder context-menu item the extension contributes |
| `--selftest` | must be run via LaunchServices for truthful permission values (see §10). print `ok`/`FAIL` per check (bundle, signature, appex present, data dir, hotkey registered, onboarding flag, AX trust, permission-pane vocabulary per OS version, accessibility scope, Screen Recording preflight, Automation → Finder state mapping, Login Item, migration fixtures), exit non-zero on failure. Never prompts for a permission. |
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
| Row height | Archicad 52, list rows as in alt-right |
| Row number | 22 pt circle, leading slot: `primary.opacity(0.07)` with a secondary digit, accent fill with a white digit when selected; blank (no circle) above 9; checkbox instead in Bookmarks delete mode; the row's icon (accent 16% tile, accent glyph) while the row is hovered |
| Row shape | List rows: radius 7, 10 pt horizontal / 6 pt vertical insets, accent 22% fill plus a 3 pt leading bar (28 pt high, 3 pt inset). Archicad rows: radius 10, 10 pt horizontal inset, 52 pt high, same accent fill and 3 pt leading bar |
| Numbers | SF rounded semibold 11, 22×22 circle; every list row's leading slot (Archicad and the three list faces), blank above 9 |
| Header | 43 pt, title 13 semibold, meta 11 secondary |
| Footer | 2 × 26 pt rows + 5 pt bottom inset (57), 10.5 pt labels, key caps 10 semibold rounded on `primary.opacity(0.08)`, radius 4, 34 pt keycap column |
| Accent | system accent; Archicad "currently front" dot = green |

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

1. `./build.sh` from a clean clone → signed app + embedded signed appex, no warnings that
   matter, no Xcode.
2. `./scripts/smoke.sh` green, screenshots of all four faces.
3. `⌘⌥A` opens the HUD above a full-screen app on another Space; `esc` closes.
4. All four faces work with the owner's real migrated data (bookmarks, ~19 KB of copies).
5. `S` saves a bookmark from each face.
6. Finder context menu and New File work from `/Applications/Apoché.app`.
7. `⌥⌘B`, `⇧⌥⌘B`, `⌃⌘H`, `⌃⌘C` no longer registered; `⌘⌥A` is.
8. `/Applications/Alt Right.app` and `/Applications/ArchiHUD.app` gone, Apoché running,
   Alt Right data folder intact for rollback.
