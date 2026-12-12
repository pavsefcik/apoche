# Apoché

A macOS menu-bar HUD for Archicad work: one `⌘⌥A` panel with running
Archicad instances, bookmarks, path history and copy history, plus a Finder
Sync extension for path and window commands. There is one panel, no Dock icon
and no popovers.

`SPEC.md` is the source of truth for behaviour and layout.

## Requirements

- Apple Silicon Mac, macOS 26 or later
- Xcode command-line tools (`swiftc`, `codesign`, `iconutil`)
- **No Xcode required:** no `.xcodeproj`, no `xcodebuild`; everything is `swiftc` + shell scripts

## Build, install, verify

```sh
./build.sh            # signed build/Apoché.app + embedded signed FinderSync.appex
./install.sh          # build, install to /Applications, register the extension
./scripts/smoke.sh    # build + signature + CLI hooks + launch + screenshots
```

`./build.sh` creates the repo-local signing identity on first run via
`scripts/setup-signing.sh` (self-signed "Apoche Local Signing" in
`signing/Apoche.keychain-db`). That identity keeps macOS permission grants
stable across rebuilds; ad-hoc signatures change on every build and TCC would
see a different app each time.

**Keychain password: `apoche-local`** (override with `APOCHE_SIGNING_PASSWORD`).
The keychain locks when the Mac sleeps, and a locked keychain makes `codesign`
put up a password dialog and fail an unattended build with
`errSecInternalComponent` — so `./build.sh` unlocks it on every run. If the
password is ever lost, `scripts/setup-signing.sh` recreates the identity under a
new certificate; macOS then asks for Accessibility (and the other permissions)
once more, because the app is signed by a new identity.

## Shortcuts

| Key | Action |
| --- | --- |
| `⌘⌥A` | open / close the HUD (global) |
| `space` | arm the search field — the `space Search` cap in the footer (silent: nothing is typed, and a space *inside* the query still types normally) |
| `⌘F` | same, for anyone who does not know the leader |
| `A` `B` `P` `C` | Archicad · Bookmarks · Path History · Copy History (`A` only when Archicad is installed) |
| `⌘1`–`⌘4`, `⇥` | the same faces, natively (`⌘1` needs Archicad installed; the numbers do not shift) |
| `←` `→` | previous / next face while the panel is at rest (inside the search field they move the caret) |
| `↑` `↓` | move selection (the `Move` cap in the footer) |
| `↩` | open / switch / commit |
| `⌥↩` | open in the other container (new window ↔ new tab) |
| `S` | the action-bar button of the face you are on: `[S] Add from Finder` (Bookmarks) or `[S] Bookmark` (Path History) |
| `1`–`9` | pick row n and open it — rows are numbered, and the number follows filter and sort |
| `M` | Merge All Finders |
| `R` | reload the instance list (Archicad face only — the list faces track their stores live) |
| `⌫` | from an empty search field, leave search mode (one press); with text, it just deletes a character |
| `esc` | cancel editor, end delete mode, clear search, leave search mode, then close |
| `⌥⌘C` | Finder's Copy as Pathname — listed for reference, Apoché does not register or run it |
| `⇧⌘G` | Finder's Go to Folder — likewise Finder's own (no longer listed in the HUD) |

**The panel is a list at rest.** Bare letters are commands only because the search
field does not take the keyboard until `space` (or `⌘F`, or a click) arms it — so
typing never switches faces, and switching faces never eats a keystroke. Arming is
silent (no alert sound): the leader key is consumed by the key monitor instead of
being left for AppKit to beep at. Any other printable key arms the field with
itself, so typing a name works without knowing the leader.

`⌘⌥A` is the HUD hot key and the only global combination Apoché
registers. `⌥⌘C` and `⇧⌘G` are Finder's own; the footer lists them so you can
find them, and the HUD swallows them while it is open (silently — pressing them
in the panel does nothing, and you press them in Finder once it closes).

## Permissions

A fresh bundle id means a fresh TCC identity, so everything is granted once to
the installed app. The first-launch window and Settings show live status and
deep-link to the exact System Settings panes:

| Permission | Why | Required |
| --- | --- | --- |
| Accessibility (26) · Device Control & Data Access (27.0–27.2) · System & App Protection Override (27.3+) | `⌘⌥A`, Archicad window titles, Finder selection and Finder commands | yes |
| Screen Recording | Project names for Archicad instances on other Spaces | optional |
| Automation → Finder | Reads the Finder selection so Add Bookmark can prefill it | optional; the row's **Connect Finder** button asks macOS for it |
| Launch at Login | Start Apoché at login (`SMAppService`) | optional |

Accessibility is the only gate for the onboarding window's Continue button.
Onboarding is reachable later from Settings (**Show Onboarding…**).

One binary serves every version: the pane is renamed at runtime by
`PermissionCatalog`, because the TCC service and the AX APIs never changed. The
same `?Privacy_Accessibility` deep link works on 26 and on 27.3 (measured); on
27.3 the scoped "Apps…" sub-pane is `?Privacy_AccessibilityApps`. If
macOS granted that permission to only some apps (a macOS 27.3 "Apps…" choice),
the row reads **Limited** and names the apps that are out of reach, instead of
claiming a grant that Finder or Archicad will refuse.

Automation → Finder is the only permission whose System Settings entry does not
exist until the app asks — macOS creates it when the consent sheet is answered,
and a denial is final until `tccutil reset AppleEvents com.pavel.apoche`. Hence
the **Connect Finder** button, and hence no prompt on a timer or from
`--selftest`.

## Migration

On first launch Apoché copies (never moves, never overwrites) Alt Right's
`bookmarks.json`, `history.json` and `copy-history.json` from
`~/Library/Application Support/Alt Right/` into
`~/Library/Application Support/Apoché/`, imports `quickPanelMode` and
`lastPickedPath` from the old defaults domain, and logs every decision to
`migration-log.txt` in the data directory. `apoche.migrated` is set only when
no copy failed, so a partial migration retries. The source folder is left
untouched for rollback. The same copy can be re-run by hand with
`./scripts/migrate.sh`.

## Test hooks

```sh
build/Apoché.app/Contents/MacOS/Apoche --version        # Apoché 0.2.1 (3)
build/Apoché.app/Contents/MacOS/Apoche --selftest       # bundle, signature, appex, data, HUD,
                                                        # hotkey, onboarding/permissions, migration
build/Apoché.app/Contents/MacOS/Apoche --list           # running Archicad instances
build/Apoché.app/Contents/MacOS/Apoche --show archicad --demo-rows 3
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --query err
build/Apoché.app/Contents/MacOS/Apoche --show paths --press down,down,s
build/Apoché.app/Contents/MacOS/Apoche --menu-selftest  # Finder context-menu items
build/Apoché.app/Contents/MacOS/Apoche --no-onboarding  # with --show/open: skip first-run window
build/Apoché.app/Contents/MacOS/Apoche --quit
```

`--query <text>` and `--press <tokens>` are QA hooks for scripted layout and
key-policy checks (`a b p c s esc return up down`, `opt-b`) on machines where
synthetic OS keyboard events are not permitted. They drive the same models and
key handler the app uses.

`--reset-onboarding` clears `apoche.onboarded` so the next launch shows the
first-run window again (QA only; combine with `--selftest` to check the pending
state in the same run). It is the only hook that writes user defaults.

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

## Settings

`Settings…` in the menu-bar menu and the HUD gear open the same window:

- **Shortcuts** — record `⌘⌥A`; refuses Copy Path's combination and any
  combination another app already owns.
- **Opening** — New window / New tab for folders opened from bookmarks and path
  history, on the right of its label; tabs need Accessibility.
- **Bookmarks** — live counts with **Manage** (opens the Bookmarks face) and
  **Clear All** for the path and copy histories (confirmation required).
- **About** — version, "Created by Pavel Šefčík" with a link to
  pavelsefcik.com.

Permission rows are one line each: name, status and the button that fixes it —
no explanatory paragraphs.
- **Permissions** — the same live rows as onboarding.
- **About** — app icon, `Apoché 0.2.1 (3)`, bundle id and the data folder.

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
