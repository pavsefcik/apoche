# Apoché

A macOS menu-bar HUD for Archicad work: one `⌘⌥A` panel with every open window,
running Archicad instances, bookmarks, path history and copy history. New File
lives in the HUD under `⌘N`. There is one panel, no Dock icon and no popovers.

`SPEC.md` is the source of truth for behaviour and layout.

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
| typing | filters the current face straight away — the search field is focused on open, so bare letters, digits and space are always text |
| `⌘A` `⌘B` `⌘H` | Apps · Bookmarks (unified saved paths) · Copy History (`⌘C` always copies the selected row on Bookmarks and Copy History) |
| `⇥` / `⇧⇥`, `←` `→` | the same faces; `← →` move the caret while the filter has text |
| `↑` `↓` | move selection (the `Move` cap in the footer) |
| `↩` | open / switch / commit |
| `⌥↩` | open in the other container (new window ↔ new tab) |
| `⌘S` | `Save from Finder` on Bookmarks — creates a pinned bookmark; on Copy History `Add as Bookmark` (first in the action bar) saves the selected path as a pinned bookmark when applicable |
| `⌘P` | pin / unpin the selected row on Bookmarks and Copy History |
| `⌘D` | add/edit description on both list faces: bookmark editor focused on description on Bookmarks; copy editor (copied text + description) on Copy History |
| `⌘⌫` | delete the selected row immediately on Bookmarks and Copy History (explicit delete removes pinned too) |
| `⌘F` | **Ask AI** — the action-bar button on Bookmarks and Copy History arms Foundation Models ranking in the search box; the prompt selects entries, never writes text; press again, `esc`, or `⌫` on an empty field to disarm |
| `⌘↩` | save in the bookmark editor (Tab / ⇧Tab cycle Path → Title → Description → Path) |
| row pin | at the fixed right edge of each row on both list faces; on hover the pin/unpin button shows — keeps the entry out of the cap and Clear All, and in its position when re-copied |
| Add/Edit description | action-bar button on both list faces (`⌘D`); on Copy History the note is shown in the row, searchable, kept on re-copy |
| `⌘1`–`⌘9` | pick row n and open it — rows are numbered, and the number follows filter and sort |
| `⌘N` | New File — asks for the format, then creates it in Finder's insertion folder and reveals it |
| `⌘M` | Merge All Finders |
| `⌘R` | reload the window list (Apps face only; the list faces track their stores live) |
| `⌘,` | Settings |
| `⌫` | deletes a character; an empty field consumes the key |
| `esc` | cancel editor, end delete mode, disarm ask mode, clear search, then close |
| `⌫` | deletes a character; an empty field disarms ask mode, else consumes the key |
| `⌥⌘C` | Finder's Copy as Pathname — listed for reference, Apoché does not register or run it |
| `⇧⌘G` | Finder's Go to Folder — likewise Finder's own (no longer listed in the HUD) |

**There is no search-arming leader any more.** The panel opens with the search
field focused on every face, so typing filters immediately and `space` is just a
space. Every HUD command carries `⌘`, which keeps bare keys free for text.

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
| Accessibility (26) · Device Control & Data Access (27.0–27.2) · System & App Protection Override (27.3+) | `⌘⌥A`, window titles, Finder selection and Finder commands | yes |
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

## Data folder

Everything lives in `~/Library/Application Support/Apoché/`: `bookmarks.json`
(unified Bookmarks + former Path History) and `copy-history.json`. Older builds
called the path history `history.json`; on launch it is renamed once to
`path-history.json`.

**rc5 merge:** on first launch, legacy `bookmarks.json` and `path-history.json`
are merged into the unified `bookmarks.json`; `path-history.json` is left in
place untouched. An rc5 `saved-paths.json` from the earlier build is simply
renamed to `bookmarks.json`. No backup copies are written. The obsolete
`shortcuts.json` is removed. Old `history.json` is still first renamed to
`path-history.json`. Existing bookmarks stay pinned; copied paths join
unpinned (duplicate paths merge, keeping the bookmark's title/use history and
filling an empty description from history). If a legacy file cannot be read the
migration writes nothing and retries next launch.

Retention is by count only — entries do not expire with age. Bookmarks keeps
250 unpinned paths (pinned and hand-added bookmarks are exempt, so there is no
limit on pinned/saved paths) and Copy History 200 entries, newest first (copies
over 20 000 characters are not recorded). Pinned entries are exempt from the cap
and from Clear All, and keep their position when the same text or path is copied
again, so things you need months later stay put.
Back up by copying the folder out, restore by copying the files back in —
**Reveal Data Folder (for Export/Import)** in Settings opens it.

## Test hooks

```sh
build/Apoché.app/Contents/MacOS/Apoche --version        # Apoché 0.201.0-rc5 (9)
build/Apoché.app/Contents/MacOS/Apoche --selftest       # bundle, signature, data, HUD,
                                                        # hotkey, onboarding/permissions, data, versions
build/Apoché.app/Contents/MacOS/Apoche --list           # running Archicad instances
build/Apoché.app/Contents/MacOS/Apoche --show apps --demo-rows 3
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --query err
build/Apoché.app/Contents/MacOS/Apoche --show bookmarks --press down,down,s
build/Apoché.app/Contents/MacOS/Apoche --no-onboarding  # with --show/open: skip first-run window
build/Apoché.app/Contents/MacOS/Apoche --quit
```

`--query <text>` and `--press <tokens>` are QA hooks for scripted layout and
key-policy checks (`cmd-a cmd-b cmd-n esc return up down`, `opt-b`) on machines
where synthetic OS keyboard events are not permitted. They drive the same models
and key handler the app uses.

`--reset-onboarding` clears `apoche.onboarded` so the next launch shows the
first-run window again (QA only; combine with `--selftest` to check the pending
state in the same run). It is the only hook that writes user defaults.

`--demo-rows` renders synthetic instances for layout QA on machines without
Archicad; the usual `--show <mode>` keeps the app running with the HUD open.

## Faces

- **Apps** — every open window, frontmost first, with Archicad's instances (project,
  workspace, PID, RAM) pinned on top. App icon per row, RAM per app, search by app
  or window name.
- **Bookmarks** — the unified saved-path list: every copied path appears
  automatically (unpinned, cap 250) alongside hand-added bookmarks (pinned).
  Search or `⌘F` ask, sort **Recently Added** (default) · Relevance · Name,
  `⌘C` copy, `⌘D` add/edit description (bookmark editor focused on description;
  its `Save` / `Add Bookmark` button shows `⌘↩`, which also saves; Tab wraps
  fields), `⌘P` pin, `⌘⌫` delete, `⌘S` Save from Finder, `↩` open (same
  window/tab behaviour, ⌥↩ for the other container as bookmarks always had).
  Right-click repeats the relevant actions with native right-aligned shortcuts
  (Open, Show in Finder, Open in Browser, Copy, Add/Edit description, Pin/Unpin,
  Delete).
- **Copy History** — filter or `⌘F` ask, sort **Recently Added** (default) ·
  Relevance · Name, colour/NCS/RAL swatches, `⌘S` **Add as Bookmark** (first in
  the action bar; when the copy is a path, saves a pinned bookmark), `⌘C` copy,
  `⌘D` Add/Edit description (opens the copy editor: edit the copied text *and*
  its description, `⌘↩` save, Tab switches fields), hover-row pin (`⌘P`),
  Delete (`⌘⌫`). Right-click repeats Open/Show in Finder/Open in Browser (when
  applicable), Copy, Add/Edit description, Add as Bookmark, Pin/Unpin, Delete
  with native right-aligned shortcuts. Clear All Unpinned lives in Settings
  only; pinned copies get a boost that decays when unused (14-day half-life).
  Colours are searchable without the model: a swatch answers to its notation
  (`#FF0000`, `RAL 3000`, `NCS S …`), its CSS name (`red`), the other
  representations (`rgb(…)`, `hsl(…)`), the nearest CSS name and the nearest RAL
  swatch, plus the words `color` / `colour` / `swatch`.

`⌘F` (the **Ask AI** button, right side of the action bar, where `⌘R Reload`
sits on the Apps face) arms the search box for Apple's on-device Foundation
Models model on both list faces (Bookmarks, Copy History):
typing a description shows the saved entries that best fit, in rank order. The
model only returns entry numbers — it never writes answers into the list. When
the model is unavailable (Apple Intelligence off, unsupported device or
language) the field says so and falls back to the plain byte filter. Requests
wait 0.8 s after the last keystroke, run one at a time with a fresh session each
time, and coalesce intermediate prompts, so fast typing cannot trigger
"too many requests".

Recall does not depend on the model alone: literal matches for the prompt's
words are searched over the full entry text (any age, any length) and are always
shown; candidates carry a snippet around the matching part instead of a fixed
prefix; and when nothing matches literally — e.g. a German prompt like `Vater`
against English copies — the model first translates the query into English
keywords (`father`), which are then matched the same deterministic way before the
model ranks the shortlist. `--ask-probe "<prompt>"` runs this exact pipeline
against `copy-history.json` and prints indices only, for diagnosing "why wasn't
it found".

`⌘S` opens the inline bookmark editor with the face-appropriate prefill; saving
returns to the Bookmarks list with the new row selected and the search field
focused. Escape steps back one level (editor → delete mode → filter → panel).
`⌘N` creates a file in Finder's folder from any face: it asks for Markdown,
plain text, rich text or CSV first.

## Settings

`Settings…` in the menu-bar menu and the HUD gear open the same window:

- **Shortcuts** — record `⌘⌥A`; refuses Copy Path's combination and any
  combination another app already owns. **Search in ArchiCAD** has an on/off
  switch and its own key recorder (default `⌘K` → `⌥⌘⇧S`); it is greyed out
  when Archicad is not installed.
- **Opening** — New window / New tab for folders opened from Bookmarks (saved
  paths and copied paths alike), on the right of its label; tabs need
  Accessibility.
- **Bookmarks** — saved paths and copies, each row showing total, pinned and
  unpinned counts with a **Clear All Unpinned** button; pinned entries are never
  removed. No Manage row.
- **About** — version, "Created by Pavel Šefčík" with a link to
  pavelsefcik.com.

Permission rows are one line each: name, status and the button that fixes it —
no explanatory paragraphs.
- **Permissions** — the same live rows as onboarding.
- **About** — app icon, `Apoché 0.201.0-rc3 (6)`, bundle id and
  **Reveal Data Folder (for Export/Import)**.

## Layout

```
Sources/     app code (menu bar, HUD, faces, Finder glue, Archicad, settings)
Resources/   Info.plist, generated AppIcon.icns + preview, en.lproj
scripts/     setup-signing.sh, gen_icon.swift, smoke.sh
build.sh     swiftc build + signing
install.sh   build → /Applications → lsregister → relaunch
```

`build/` and `signing/` are generated and gitignored.
