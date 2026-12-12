# Apoché

A macOS menu-bar HUD that merges [Alt Right](../alt-right) and
[ArchiHUD](../archihud): one `⌘⌥A` panel with Archicad instances, bookmarks,
path history and copy history, plus Alt Right's Finder Sync extension.

`SPEC.md` is the source of truth. Stage M0 (this tree) is the scaffold: app and
extension build and install with scripts, the menu-bar item exists, the icon is
generated, and Alt Right's data can be migrated. The HUD itself lands next.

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

Alt Right data is copied (never moved, never overwritten) by:

```sh
./scripts/migrate.sh
```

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
