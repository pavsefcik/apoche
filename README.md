# Apoché

A macOS menu-bar HUD that merges [Alt Right](../alt-right) and
[ArchiHUD](../archihud): one `⌘⌥A` panel with Archicad instances, bookmarks,
path history and copy history, plus Alt Right's Finder Sync extension.

`SPEC.md` is the source of truth. The app has the single HUD panel with all
four faces — Archicad instances, bookmarks, path history and copy history —
plus the inline bookmark editor (`S`). The Finder Sync extension is still a
skeleton. `⌘⌥A` (or a left click on the status item) toggles the HUD; right
click shows the menu.

## Requirements

- Apple Silicon Mac, macOS 26 or later
- Xcode command-line tools (`swiftc`, `codesign`, `iconutil`)
- No Xcode project: everything is `swiftc` + shell scripts

## Build, install, verify

```sh
./build.sh            # signed build/Apoché.app + embedded signed FinderSync.appex
./install.sh          # build, install to /Applications, register the extension
./scripts/smoke.sh    # build + signature + CLI hooks + launch + screenshot
```

`./build.sh` creates the repo-local signing identity on first run via
`scripts/setup-signing.sh` (self-signed "Apoche Local Signing" in
`signing/Apoche.keychain-db`). That identity is what keeps macOS permission
grants stable across rebuilds: ad-hoc signatures change on every build and TCC
would see a different app each time.

Alt Right data is copied (never moved, never overwritten) by the app on first
launch, and can be re-run by hand with:

```sh
./scripts/migrate.sh
```

## HUD

One `NSPanel` hosts every face: header (43 pt), one hairline, content, two
33 pt footer rows. The Archicad face is 480 pt wide and grows by 56 pt per
instance; the other faces are 600 × 590. `↑↓`/`jk` move, `↩` switches, `1–9`
pick directly, `esc` closes, `r` reloads, and `A B P C` switch modes while no
search field has focus (`⌥A ⌥B ⌥P ⌥C` always do). The panel closes on `esc`,
`⌘⌥A`, a click outside, or when another app comes forward, and restores the
previous app's focus.

## Test hooks

```sh
build/Apoché.app/Contents/MacOS/Apoche --version       # Apoché 0.1.0 (1)
build/Apoché.app/Contents/MacOS/Apoche --selftest      # bundle, signature, appex, data, HUD, hotkey
build/Apoché.app/Contents/MacOS/Apoche --list          # running Archicad instances
build/Apoché.app/Contents/MacOS/Apoche --show archicad --demo-rows 3
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --query err
build/Apoché.app/Contents/MacOS/Apoche --show paths --press down,down,s
build/Apoché.app/Contents/MacOS/Apoche --no-onboarding   # with --show/open: skip the first-launch window
build/Apoché.app/Contents/MacOS/Apoche --quit
```

`--reset-onboarding` clears `apoche.onboarded` so the next launch shows the
first-run window again (QA only; combine with `--selftest` to check the pending
state in the same run). It is the only hook that writes user defaults.

`--query <text>` and `--press <tokens>` are QA hooks for scripted layout and
key-policy checks (`a b p c s esc return up down`, `opt-b` …) on machines where
synthetic OS keyboard events are not permitted. They drive the same models and
key handler the app uses.

`--demo-rows` renders synthetic instances for layout QA on machines without
Archicad; the usual `--show <mode>` keeps the app running with the HUD open.

## Faces

- **Bookmarks** — search, relevance/name/recent sort, pin, inline add/edit
  (multi-select delete), open.
- **Path History** — filter, copy, open, add bookmark, delete, clear.
- **Copy History** — filter, colour/NCS/RAL swatches, copy, delete, clear.
- **ArchiCAD** — running instances with project, workspace, PID and RAM.

`S` opens the inline bookmark editor with the face-appropriate prefill; saving
returns to the Bookmarks list with the new row selected and the search field
focused. Escape steps back one level (editor → delete mode → filter → panel).

A one-time migration on first launch copies Alt Right's data files into
`~/Library/Application Support/Apoché/`, imports `quickPanelMode` and
`lastPickedPath`, and logs the result to `migration-log.txt` there.

## Permissions

A new bundle id (`com.pavel.apoche`) means a new TCC identity, so everything is
granted once, to Apoché:

| Permission | Why | Required |
| --- | --- | --- |
| Accessibility | `⌘⌥A` hotkey, Archicad window titles, Finder selection | yes |
| Screen Recording | Project names for Archicad instances on other Spaces | optional |
| Automation → Finder | Go to Folder / Connect to Server via Finder | yes for those commands |
| Login at Login | Start automatically at login (`SMAppService`) | optional |

The launch onboarding window deep-links to the exact System Settings panes and
shows live status. Accessibility is the only gate for "Continue".

## Layout

```
Sources/     app code (menu bar, HUD, faces, Finder glue, Archicad, settings)
Extension/   Finder Sync appex (sandboxed)
Resources/   Info.plist, generated AppIcon.icns + preview, en.lproj
scripts/     setup-signing.sh, gen_icon.swift, migrate.sh, smoke.sh
build.sh     swiftc build + inside-out signing
install.sh   build → /Applications → pluginkit/lsregister → relaunch
```

`build/` and `signing/` are generated and gitignored.
