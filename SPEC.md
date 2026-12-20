# Apoché — product + build spec

Source of truth for behaviour and layout. Read before touching code.

## 0. Basics

| | |
| --- | --- |
| Display name | **Apoché** (accent kept in every user-visible string) |
| Version | **0.201.0-rc5** (`CFBundleShortVersionString`), build 9 |
| Deployment floor | **macOS 26.0** (`-target arm64-apple-macos26.0`) |
| Build | `swiftc` + shell scripts only; no Xcode project |
| Swift language mode | `-swift-version 5` |
| App kind | `LSUIElement`, menu-bar only, no Dock icon |
| Bundle ID | `com.pavel.apoche` |
| URL scheme | `apoche://` |
| Signing identity | `Apoche Local Signing` (self-signed, repo-local keychain) |
| Data dir | `~/Library/Application Support/Apoché/` |
| One HUD | one borderless non-activating `HUDPanel`; no `NSPopover` |

Repo layout: `Sources/` app code, `Resources/` Info.plist + icon + strings,
`scripts/` signing/icon/smoke, `build.sh`, `install.sh`, `README.md`.
`build/` and `signing/` are generated and gitignored.

## 1. Build and install

- `./build.sh`: `swiftc -O -swift-version 5 -target arm64-apple-macos26.0` with
  AppKit, SwiftUI, Carbon, ServiceManagement, FoundationModels; assembles
  `build/Apoché.app`; signs with the local identity.
- `./install.sh`: build → quit running copy → copy to `/Applications/Apoché.app`
  → `lsregister` → relaunch.
- Signing identity is created on first build by `scripts/setup-signing.sh` in
  `signing/Apoche.keychain-db`; password `apoche-local` (override
  `APOCHE_SIGNING_PASSWORD`). `build.sh` unlocks the keychain each run so
  unattended builds do not fail with `errSecInternalComponent`.

## 2. HUD panel

Fixed width **640 pt**, content height **480 pt**, header 43 pt, action bar
38.5 pt, footer 57 pt (2 × 26 pt rows + 5 pt inset) → panel height **581 pt**.
Every face uses the same dimensions.

- Borderless, non-activating, floating, joins all Spaces, transparent
  background with `hudWindow` visual effect, 16 pt continuous corners.
- Opens centered on the screen under the pointer. Closing returns it to that
  opening position. Dragging the header (or panel background) moves it anywhere;
  face switches keep the dragged position.
- Search field focused on open and after face switches. Bare letters/digits/
  space type into the filter; all commands use `⌘`.
- Esc steps back one level: editor → disarm Ask AI → clear search → close.
- Click outside, switching app, Spotlight, or `⌘⌥A` close it; previous app gets
  focus restored.
- `--show`/onboarding/settings rules: see `main.swift` and `AppDelegate.swift`.

Footer:
- Row 1 hints: `← → Switch`, `↩ Select`, `⌘1–9 Direct`, `esc Close`,
  `⌘P Pin`, right-aligned `⌥⌘C Copy Path in Finder`.
- Row 2 buttons: `⌘A Apps`, `⌘B Bookmarks`, `⌘H Copy History`, right-aligned
  `⌘M Merge All Finder Windows`, `⌘N New File`.

## 3. Faces

### Apps
Every open window, frontmost first; Archicad instances pinned on top with
project/workspace/PID/RAM. App icon per row, RAM per app, search by app or
window name. `⌘R` reloads. Action bar right-aligned `[⌘R] Reload`.

### Bookmarks
Unified saved-path list, backed by `bookmarks.json`.

- Auto-captured copied paths appear unpinned (title = automatic from path).
  Hand-added bookmarks (`⌘S` Save from Finder) are pinned automatically.
- Cap: 250 unpinned entries; pinned entries are exempt.
- Re-copying a path refreshes its date and keeps title, description, pin and
  use counts; pinned rows keep their position, unpinned move to top.
- Rows: title, description (with note icon), path, fixed trailing pin slot
  (button on hover). Number badge 1–9; hover swaps number for path icon.
- Sort: **Recently Added** (default) · **Relevance** · **Name**.
  - Relevance filters with `FuzzyMatcher` (every query word substring or fuzzy
    ratio ≥ 0.8 over title+description+path) and scores words by field:
    title 1.0, basename 0.88, description 0.75, path 0.72; exact/prefix/
    boundary/substring/subsequence/fuzzy tiers plus multi-word phrase bonus.
    Ties: pinned, frecency (recency bucket × log open count), stored order,
    title, path.
  - Recently Added sorts by date descending; undated entries keep stored order.
- Action bar: `[⌘S] Save from Finder`, `[⌘C] Copy`, `[⌘D] Add/Edit
  description`, `[⌘⌫] Delete`, right-aligned `[⌘F] Ask AI`.
- Hover pin/unpin button at row right; `⌘P` toggles selected row.
- Right-click menu: Open (↩), Show in Finder, Open in Browser (http/https),
  Copy (⌘C), Add/Edit description (⌘D), Pin/Unpin (⌘P), Delete (⌘⌫), with
  native right-aligned shortcuts.
- Opening uses `BookmarkCoordinator.open` → `BookmarkOpener`: folder window/tab
  preference, `⌥↩` other container, URLs in browser, network shares via URL,
  missing path alert with Edit/Remove, frecency updates.
- Bookmark editor replaces the face body: Path, Title, Description, pin toggle
  in the top-right corner, `⌘↩` Save/Add Bookmark (keycap shown on button),
  `esc` cancel, Tab / ⇧Tab cycle Path → Title → Description → Path.
  Add flows prefill from Finder selection / last picked path / clipboard and
  pin automatically; adding a path already captured unpinned edits/pins it in
  place.
- `⌘S` on this face opens the editor.
- Empty state: "No saved paths yet" + hint.

### Copy History
Clipboard text history, backed by `copy-history.json`.

- Cap: 200 unpinned entries; copies > 20 000 characters rejected; whitespace-only
  ignored; pinned entries exempt. Re-copying existing text dedupes, refreshes
  date; pinned keeps position, unpinned moves to top.
- Rows: preview (first line + flattened detail), colour summary/swatches,
  description, date + character count, fixed trailing pin slot. Colours parse
  whole-entry notations: hex, rgb/rgba/hsl/hsla/hsv/hsva, triplets, CSS names,
  NCS, RAL Classic; colour rows get swatch and tooltip with notations,
  nearest CSS name/RAL and contrast.
- Colour search without AI: `ColorLiteral.searchTerms` adds source, notation,
  label/name, hex, rgb, hsl, nearest CSS name, nearest RAL, and `color` /
  `colour` / `swatch` to `CopyRow.searchBytes` and ask snippets.
- Title/subtitle search is over full entry text + description + colour terms.
  Every query word must occur (any order); single word = substring.
- Sort: **Recently Added** (default) · **Relevance** · **Name**.
  - Relevance: words scored title 1.0, description 0.8, body 0.55 with
    exact/prefix/boundary/substring tiers + phrase bonus; ties date, stored
    order.
  - Recently Added: effective date + pinned boost (up to +14 days × decay).
  - Pinned boost: `0.5^(idleDays/14)` from `lastUsedAt` (fallback `date`).
    Pinning sets `lastUsedAt`; copying from HUD (`markUsed`) refreshes it.
    Relevance adds `0.30 × boost`; stale pins sink naturally. Name sort is
    alphabetical.
- Action bar: `[⌘S] Add as Bookmark` (disabled unless selected copy is a
  path/URL; saves a pinned bookmark, editing existing entry in place),
  `[⌘C] Copy`, `[⌘D] Add/Edit description`, `[⌘⌫] Delete`, right-aligned
  `[⌘F] Ask AI`. Copy shows a "Copied" toast.
- Hover pin/unpin at row right; `⌘P`.
- Right-click menu: Open (↩), Show in Finder, Open in Browser, Copy (⌘C),
  Add/Edit description (⌘D), Add as Bookmark (⌘S), Pin/Unpin (⌘P), Delete
  (⌘⌫), with native right-aligned shortcuts.
- `⌘D` opens the copy editor replacing the face body: TextEditor for the copy
  text, TextEditor for description, pin toggle top-right, `⌘↩` Save (keycap
  shown), `esc` cancel, Tab / ⇧Tab switches Copy ↔ Description. Saving updates
  entry in place (text is identity; duplicate text rejected, empty/too long
  rejected), preserves date/pin/position, selects edited row.
- `⌘S` adds selected path as pinned bookmark when applicable; otherwise beeps.

### Ask AI (`⌘F`, both list faces)
- Toggle arms model ranking in the search field (sparkles icon, `Ask AI` chip,
  prompt placeholder); second press, `esc`, or `⌫` on empty field disarms.
- `SemanticRanker` uses on-device `SystemLanguageModel` via FoundationModels
  (`@Generable` index list). Model returns only indices; it never writes text.
- Candidates: literal matches for query tokens (and expanded keywords) first,
  then pinned, then newest, capped at 40; each candidate is a snippet around the
  first keyword hit (head+tail otherwise).
- Literal matches (full text) are always shown and merged into the result even
  if model omits them. If no literal match exists, model first translates the
  query to English keywords (e.g. `Vater` → `father`), which are matched
  literally across all entries before ranking.
- `AskSession`: 0.8 s debounce, single-flight (one request at a time), coalesces
  intermediate prompts (newest wins), one retry after 0.4 s, stale results
  dropped, failure falls back to plain filtering with status text.
  `SemanticRanker` creates a fresh `LanguageModelSession` per request behind a
  busy gate.
- Availability `.unavailable(reason)` shows a short note and falls back to plain
  filter. Ask results keep model order.

## 4. Keyboard

| Key | Action |
| --- | --- |
| `⌘⌥A` (global) | open / close HUD |
| typing | filter current face |
| `⌘A` `⌘B` `⌘H` | Apps · Bookmarks · Copy History |
| `⇥` / `⇧⇥`, `←` `→` (empty filter) | cycle faces |
| `↑` `↓` | move selection |
| `↩` | open / commit |
| `⌥↩` | open in other container |
| `⌘C` | copy selected row (list faces) |
| `⌘S` | Save from Finder (Bookmarks) / Add as Bookmark (Copy History, when applicable) |
| `⌘P` | pin/unpin selected row |
| `⌘D` | Add/Edit description (bookmark or copy editor) |
| `⌘⌫` | delete selected row immediately (in fields: delete text) |
| `⌘F` | toggle Ask AI |
| `⌘↩` | save editor; Tab/⇧Tab cycles fields |
| `⌘1…⌘9` | pick row n and open |
| `⌘N` | New File picker (Markdown/plain/rich text/CSV) |
| `⌘M` | Merge All Finder Windows |
| `⌘R` | reload window list (Apps only) |
| `⌘,` | Settings |
| `⌫` | delete character; empty field disarms Ask AI / consumes |
| `esc` | cancel editor, disarm Ask AI, clear search, close |
| `⌥⌘C`, `⇧⌘G` | Finder's own commands; listed, swallowed inside HUD |

Editors and focused text fields own their keys except Esc and Tab cycling.

## 5. Settings

Window 520 pt titled; sections:
- Shortcuts: HUD hot key recorder, ArchiCAD search toggle + recorder
  (`⌘K` default); refuses conflicting combos.
- Opening: New window / New tab for folder opens; tabs need Accessibility.
- Bookmarks: rows for saved paths and copies showing total/pinned/unpinned
  counts with **Clear All Unpinned**; pinned entries are never cleared.
- Permissions: shared rows with onboarding.
- About: app icon, version from bundle, "Created by Pavel Šefčík",
  pavelsefcik.com, **Reveal Data Folder (for Export/Import)**.

## 6. Data folder

`~/Library/Application Support/Apoché/`:
- `bookmarks.json` — `Bookmark` array: path, title, description, lastOpenedAt?,
  openCount, pinned, date?.
- `copy-history.json` — `CopyEntry` array: text, date, pinned, description,
  lastUsedAt?.

No expiry by age; caps/clear only remove unpinned entries. Files written
atomically, mode 0600. Export/import = copy folder out/back.

## 7. Permissions and onboarding

Onboarding gates on Accessibility; later reachable from Settings.
Rows: Accessibility (pane name by OS via `PermissionCatalog`: 26 =
Accessibility, 27.0–27.2 = Device Control & Data Access, 27.3+ = System & App
Protection Override), Screen Recording (optional, Archicad other-Space names),
Automation → Finder (optional, explicit **Connect Finder** button; denial final),
Launch at Login (`SMAppService`). `--selftest` never prompts; maps OSStatus
fixtures instead.

## 8. CLI test hooks

| Flag | Effect |
| --- | --- |
| `--version` | print `Apoché 0.201.0-rc5 (9)` |
| `--selftest` | bundle/signature/data/hotkey/onboarding/permissions/focus/shortcuts/version checks; prints `ok`/`FAIL`; exit non-zero on failure |
| `--show <apps\|bookmarks\|copies>` | launch with that face open |
| `--query <text>` / `--press <tokens>` | scripted filter / key policy (`cmd-a`, `cmd-b`, `cmd-h`, `tab`, `return`, `down`, `cmd-c`, …) |
| `--demo-rows <n>` | synthetic Archicad rows for Apps layout QA |
| `--ask-probe <prompt>` | run Ask AI pipeline against `copy-history.json`, print indices only |
| `--reset-onboarding`, `--no-onboarding` | onboarding QA |
| `--list` | running Archicad instances |
| `--quit` | terminate running instance |

## 9. Visual tokens

- Row: 1–9 badge 22 pt circle / hover rounded square with icon; title 13 pt
  semibold; description/note 10.5 pt secondary with bubble glyph; path 10.5 pt
  monospaced secondary; date/count caption2 tertiary; selection fill accent
  0.22 + 3 pt leading bar; hover 0.07.
- Search field: 13 pt plain field, 8 pt rounded background, secondary icon,
  `Ask AI` chip/accent border when armed.
- Action bar buttons: `PanelButtonStyle` — 12 pt medium, radius 7, primary 0.08
  fill, white 0.12 border, 11 pt horizontal padding; keycap 9.5 pt semibold
  rounded in 22 pt slot. Keyed buttons with changing labels keep fixed width
  where requested (description/add actions).
- Footer: two 26 pt rows, 34 pt keycap column, 10 pt semibold rounded keycaps,
  10.5 pt labels, 6 pt spacing, 12 pt horizontal padding.
- About card / settings cards radius 12.

## 10. Icon

Menu bar `square.stack.3d.up.fill` 18 pt medium template. App icon from
`scripts/gen_icon.swift` → `AppIcon.icns`: off-white `#FAFAFA` squircle tile,
black three-layer stack glyph, no gradient/colour.
