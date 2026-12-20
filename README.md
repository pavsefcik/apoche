# Apoché

A macOS menu-bar command palette for the things you save and reuse: **bookmarks
and saved paths**, **copy history** with descriptions and pinned items, **quick
actions** like `⌘N` New File, and **Ask AI** powered by Apple's on-device
Foundation Models. One `⌘⌥A` panel, no Dock icon, no popovers.

`SPEC.md` is the source of truth for behaviour and layout.

## Preview

<p align="center">
  <img src="docs/screenshots/bookmarks.png" width="420" alt="Bookmarks — saved paths, descriptions and pinned items">
  <img src="docs/screenshots/copy-history.png" width="420" alt="Copy History — colours, swatches and notes">
</p>
<p align="center">
  <img src="docs/screenshots/apps.png" width="420" alt="Apps — every open window with Archicad instances">
</p>

## Requirements

- Apple Silicon Mac, macOS 26 or later
- Xcode command-line tools (`swiftc`, `codesign`, `iconutil`)
- **No Xcode required:** no `.xcodeproj`, no `xcodebuild`; everything is `swiftc` + shell scripts

## Build, install, verify

```sh
./build.sh            # signed build/Apoché.app
./install.sh          # build, install to /Applications, register, relaunch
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
| typing | filters the current face straight away — the search field is focused on open, so bare letters, digits and space are text |
| `⌘A` `⌘B` `⌘H` | Apps · Bookmarks · Copy History |
| `⇥` / `⇧⇥`, `←` `→` | cycle faces; `← →` move the caret while the filter has text |
| `↑` `↓` | move selection |
| `↩` | open / switch / commit |
| `⌥↩` | open in the other container (new window ↔ new tab) |
| `⌘C` | copy the selected row on Bookmarks and Copy History |
| `⌘S` | `Save from Finder` on Bookmarks (creates a pinned bookmark); `Add as Bookmark` on Copy History when the copy is a path |
| `⌘P` | pin / unpin the selected row on Bookmarks and Copy History |
| `⌘D` | add / edit description: bookmark editor (focused on description) on Bookmarks; copy editor (copied text + description) on Copy History |
| `⌘⌫` | delete the selected row immediately on Bookmarks and Copy History (explicit delete removes pinned too) |
| `⌘F` | **Ask AI** — arms Foundation Models ranking in the search box; press again, `esc`, or `⌫` on an empty field to disarm |
| `⌘↩` | save in the bookmark / copy editor; Tab / ⇧Tab cycle fields |
| `⌘1`–`⌘9` | pick row n and open it — the number follows filter and sort |
| `⌘N` | New File — choose a format, create it in Finder's insertion folder and reveal it |
| `⌘M` | Merge All Finder Windows |
| `⌘R` | reload the window list (Apps face only; the list faces track their stores live) |
| `⌘,` | Settings |
| `⌫` | delete a character; an empty field disarms Ask AI or consumes the key |
| `esc` | cancel editor, disarm Ask AI, clear search, then close |
| `⌥⌘C` | Finder's Copy as Pathname — listed in the footer, not run by the HUD |
| `⇧⌘G` | Finder's Go to Folder — likewise Finder's own |

`⌘⌥A` is the only global shortcut Apoché registers. Every HUD command carries
`⌘`, so bare keys type into the search field.

## Permissions

A fresh bundle id means a fresh TCC identity, so everything is granted once to
the installed app. Onboarding and Settings show live status and deep-link to the
exact System Settings panes:

| Permission | Why | Required |
| --- | --- | --- |
| Accessibility (26) · Device Control & Data Access (27.0–27.2) · System & App Protection Override (27.3+) | `⌘⌥A`, window titles, Finder selection and Finder commands | yes |
| Screen Recording | Project names for Archicad instances on other Spaces | optional |
| Automation → Finder | Reads the Finder selection so Save from Finder can prefill it | optional; **Connect Finder** asks macOS for it |
| Launch at Login | Start Apoché at login (`SMAppService`) | optional |

Accessibility is the only gate for the onboarding Continue button. Onboarding is
reachable later from Settings (**Show Onboarding…**).

The Accessibility pane is renamed at runtime by `PermissionCatalog`. The same
`?Privacy_Accessibility` deep link works on 26 and 27.3; on 27.3 the scoped
"Apps…" sub-pane is `?Privacy_AccessibilityApps`. When macOS grants that
permission to only some apps, the row reads **Limited** and names the apps out of
reach.

Automation → Finder only appears in System Settings after the app asks; a denial
is final until `tccutil reset AppleEvents com.pavel.apoche`. That is why the
**Connect Finder** button exists and no prompt fires on a timer or from
`--selftest`.

## Data folder

`~/Library/Application Support/Apoché/` holds `bookmarks.json` (saved paths:
bookmarks + copied paths) and `copy-history.json`. Use **Reveal Data Folder (for
Export/Import)** in Settings to get there.

- Bookmarks keeps 250 unpinned paths; pinned entries and hand-added bookmarks are
  exempt.
- Copy History keeps 200 unpinned copies; copies over 20 000 characters are not
  recorded.
- Entries do not expire by age. Pinned entries are exempt from the cap and from
  Clear All Unpinned, and keep their position when the same text or path is
  copied again.
- Pinned copies get a relevance/time boost that decays with disuse (14-day
  half-life); pinning or copying from the HUD refreshes it.

## Test hooks

```sh
build/Apoché.app/Contents/MacOS/Apoche --version        # Apoché 0.201.0-rc5 (9)
build/Apoché.app/Contents/MacOS/Apoche --selftest       # bundle, signature, data, HUD,
                                                        # permissions, focus, shortcuts, versions
build/Apoché.app/Contents/MacOS/Apoche --list           # running Archicad instances
build/Apoché.app/Contents/MacOS/Apoche --show apps --demo-rows 3
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --query err
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --press down,down,s
build/Apoché.app/Contents/MacOS/Apoche --no-onboarding  # with --show/open: skip first-run window
build/Apoché.app/Contents/MacOS/Apoche --ask-probe "Vater"
build/Apoché.app/Contents/MacOS/Apoche --quit
```

`--query <text>` and `--press <tokens>` drive the same models and key handler
the app uses. `APOCHE_DATA_DIR=<dir>` overrides the data folder for
screenshots/demos without touching your real data. `--reset-onboarding` clears `apoche.onboarded` so the next launch
shows the first-run window again. `--ask-probe "<prompt>"` runs the Ask AI
pipeline against `copy-history.json` and prints indices only.

## Faces

- **Apps** — every open window, frontmost first, with Archicad's instances
  (project, workspace, PID, RAM) pinned on top. App icon per row, RAM per app,
  search by app or window name.
- **Bookmarks** — every copied path appears automatically (unpinned, capped at
  250) alongside hand-added bookmarks (pinned, unbounded). Sort **Recently
  Added** · **Relevance** · **Name**. Action bar: `⌘S` Save from Finder, `⌘C`
  Copy, `⌘D` Add/Edit description, `⌘⌫` Delete, `⌘F` Ask AI. Hover row right
  edge: pin/unpin. Right-click: Open, Show in Finder, Open in Browser, Copy,
  Add/Edit description, Pin/Unpin, Delete with native right-aligned shortcuts.
  Bookmark editor: Path, Title, Description, pin toggle in the top-right corner,
  `⌘↩` save, Tab wraps Path → Title → Description → Path.
- **Copy History** — copied text with colour/NCS/RAL swatches and searchable
  colour names/notations; sort **Recently Added** · **Relevance** · **Name**.
  Action bar: `⌘S` Add as Bookmark (path-like copies), `⌘C` Copy, `⌘D`
  Add/Edit description, `⌘⌫` Delete, `⌘F` Ask AI. Hover row right edge:
  pin/unpin. Right-click: Open, Show in Finder, Open in Browser, Copy,
  Add/Edit description, Add as Bookmark, Pin/Unpin, Delete with native
  right-aligned shortcuts. Copy editor: edit the copied text and its
  description, pin toggle in the top-right corner, `⌘↩` save, Tab switches
  fields.

Sorting **Relevance** scores query words against title (1.0), description (0.8)
and body (0.55) with exact/prefix/word-boundary/substring tiers plus a
whole-phrase bonus (bookmarks also weight the path basename and use fuzzy
word matches). Pinned rows get a decaying boost while fresh.

### Ask AI (`⌘F`)

Arms the search box for Apple's on-device Foundation Models model on both list
faces. The prompt selects and orders existing entries; the model returns only
entry numbers, never text answers. When the model is unavailable, the field says
so and falls back to plain filtering.

Recall is hybrid: literal matches are searched over full entries and always
shown; candidates keep a snippet around the match; if nothing matches literally
the model translates the query into English keywords first, then those keywords
are matched across the whole collection before ranking. Requests wait 0.8 s
after the last keystroke, run one at a time with a fresh session, coalesce
intermediate prompts, and retry once before falling back.

## Settings

- **Shortcuts** — record the HUD hot key; refuses Copy Path's combination and
  combinations owned by other apps. **Search in ArchiCAD** has an on/off switch
  and its own recorder (default `⌘K` → `⌥⌘⇧S`).
- **Opening** — New window / New tab for folders opened from Bookmarks; tabs
  need Accessibility.
- **Bookmarks** — saved paths and copies, each showing total, pinned and
  unpinned counts with **Clear All Unpinned** (pinned entries stay).
- **Permissions** — the same live rows as onboarding.
- **About** — version, "Created by Pavel Šefčík", pavelsefcik.com and **Reveal
  Data Folder (for Export/Import)**.

## Layout

```
Sources/     app code (menu bar, HUD, faces, Finder glue, Archicad, settings)
Resources/   Info.plist, generated AppIcon.icns + preview, en.lproj
scripts/     setup-signing.sh, gen_icon.swift, smoke.sh
build.sh     swiftc build + signing
install.sh   build → /Applications → lsregister → relaunch
```

`build/` and `signing/` are generated and gitignored.
