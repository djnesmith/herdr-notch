Read this before merging upstream. Every item must still work after the merge.

# Fork features

What `djnesmith/herdr-notch` changes from `advpropsys/herdr-notch`. The list comes from
`git log upstream/main..herdr-app` (branch `herdr-app`, cut from `djnesmith` on 2026-12-07). Rule: every change adds its entry here and a line to the
fork block at the top of `README.md`, in the same commit.

After a merge, run `swift test`, then `./build.sh /Applications` and
`"/Applications/Herdr Notch.app/Contents/MacOS/HerdrNotch" --dump`, then the checks below.
Upstream has no updater and no network code, so there is nothing to remove for that rule.

## Security

### 1. David's signing identity and bundle ID
`build.sh` signs with `$SIGN_IDENTITY`, else this Mac's one "Apple Development" identity (it stops if
it finds none or several), with the hardened runtime, instead of upstream's ad hoc signature.
Upstream ignores a failed signature (`|| true`); here a failed signature stops the build. The bundle ID is `com.djnesmith.herdr-notch`. No entitlements.
`SIGN_IDENTITY=- ./build.sh` still gives an ad hoc build. Install with `./build.sh /Applications`.
- Files: `build.sh`, `Support/Info.plist`
- Check: `codesign -dv --verbose=2 "/Applications/Herdr Notch.app"` shows
  `Identifier=com.djnesmith.herdr-notch`, `TeamIdentifier=` your team (read it with `codesign -dv`) and `flags=0x10000(runtime)`.

## Features

### 2. Terminal herdr as a source: removed 2026-12-07, Herdr app only
David moved from the `herdr` TUI to the Herdr app on 2026-11-29. His words (2026-12-06): "herdr-notch we
need to switch to a branch that works with herdr app not tui". Branch `herdr-app` takes out the TUI source
(`TerminalHerdr.swift`, the `source` default, the terminal branches in `Store.swift` and `--dump`). The
app is read exactly as upstream reads it: the first line of `hc events --json`, `hc read <t> --lines 20`
for the detail card, `herdr-app status` for the space in front, and on a click `herdr-app do space.select
--id <space>` then `herdr-app do pane.focus --terminal <t>`.
- An old `defaults write com.djnesmith.herdr-notch source ...` value is now ignored;
  `defaults delete com.djnesmith.herdr-notch source` clears it.
- `Store.parseSnapshot` and `Store.jumpCommands` are split out of `snapshot()` and `jump(to:)` only so the
  tests can reach them.
- Files: `Sources/HerdrNotch/Store.swift`, `main.swift` (no `source:` line), `Model.swift` (no `"claude"` name),
  `Tests/HerdrNotchTests/AppSourceTests.swift`; deleted `TerminalHerdr.swift` and `TerminalHerdrTests.swift`
- Check: `swift test` passes. `HerdrNotch --dump` lists the app's agents.

### 3. Almost nothing over the menu bar while closed
Upstream draws counters (left of the notch), a small last-hour trace (right of it) and a one-line
announcement under it, over the menu bar. The right side hid the status icons next to the notch,
including macOS's "<<" button for icons that don't fit, and both sides opened the panel when the
pointer rested on them. Here the closed state
is the hardware notch and nothing else: the window is the notch's own rectangle, nothing is drawn
(the notch is the camera cutout, so nothing drawn there would show), and no status shows until the
panel opens, except for the "needs you" strip (#5) below the menu bar and one small mark left of the
notch (#6). Nothing is ever drawn right of the notch. Only the notch, or a click on the mark, opens the panel. The open panel floats below the menu bar and takes
clicks only on itself, its detail card and the notch-wide strip above it.
- Files: `Sources/HerdrNotch/NotchView.swift` (`RootView.size`), `Window.swift` (`Zones`, `smallFrame`,
  `tick`), `main.swift` (render size), `Tests/HerdrNotchTests/ZonesTests.swift`
- After an upstream merge, keep `RootView.size` returning the notch size while closed, whatever upstream
  adds to the closed view.
- Upstream 7812838 (merged 2026-12-07) has two halves. Its pointer timer that rests away from the notch
  applies here. Its stepped marks (`Mark.stepped`, used by `Count` in the closed view) do not run here,
  because the closed view they draw in is gone; the code stays so upstream merges stay easy.
- Check: `swift test` passes (`testClosedNotchIsTheHardwareNotchWhateverTheAgentsDo`). With agents
  running, nothing shows right of the notch; status items and "<<" click normally; resting on the
  notch opens the panel.

### 4. App icon
Upstream ships no icon, so Finder, Spotlight and System Settings showed the generic app icon. The
fork's icon is original: a dark rounded square with the notch at its top edge and three dots in the
app's status colors. `Support/make-icon.swift` draws it; `Support/AppIcon.icns` is its output, which
`build.sh` copies into `Contents/Resources`, and `Support/Info.plist` names it (`CFBundleIconFile`).
- Rebuild the icon: `swift Support/make-icon.swift && iconutil -c icns Support/AppIcon.iconset -o Support/AppIcon.icns && rm -r Support/AppIcon.iconset`
- Files: `Support/make-icon.swift`, `Support/AppIcon.icns`, `Support/Info.plist`, `build.sh`
- Check: `ls "/Applications/Herdr Notch.app/Contents/Resources/AppIcon.icns"`; Finder shows the icon.

### 5. A "needs you" strip
The closed notch shows nothing (#3), so when an agent starts waiting on David a small strip drops in
below the menu bar, where the open panel sits, with one row per agent: "<space> needs you". Clicking a
row jumps there (the same `herdr-app do space.select` + `pane.focus` as the panel). It goes after 5 s, but not
while the pointer is on it. Several at once share one strip (4 rows, then "and N more"). No sound.
- Trigger: an agent entering the `blocked` state in herdr-core's status (`status.state` in
  `hc events --json`; its `kind` says why, e.g. `permission`). `done`, `idle` and `working` never fire,
  and neither do child agents. Once per transition: no
  repeat while it stays blocked; again only after it leaves and comes back. Agents already blocked when
  the app starts don't fire.
- Not for the space in front of you: the Herdr app's current space (`herdr-app status`) while Herdr is the
  front app. If another app is in front, it shows.
- Only live terminals with a status in herdr-core's snapshot can fire; a plain shell has none.
- Nothing goes in the menu bar row: the strip's top edge is below it, and while it shows the window
  takes clicks only on the strip.
- The strip runs on the 40 Hz pointer timer (`tick` -> `stripTick`). Upstream turns that timer off while the
  pointer is away from the notch (7812838), so a new strip turns it back on (`stripWatch`), and it stays on
  until the strip is gone (`PointerTimer`). `notchRect`, which wakes it, is the hardware notch (#3).
- Files: `Sources/HerdrNotch/NeedsYou.swift` (new), `Store.swift` (`strip`, `showStrip`), `Window.swift`
  (`stripTick`, `Zones.strip`, `stripWatch`, `PointerTimer`), `NotchView.swift`,
  `Tests/HerdrNotchTests/NeedsYouTests.swift`
- Check: `swift test` passes.

### 6. A mark left of the notch
Nothing was drawn while closed (#3), so there was no sign the app was running. Upstream's left ear
(counts for waiting and working agents, 58-98 pt wide) comes back trimmed to one 8 pt dot in a 32 pt
strip flush against the notch's left edge, in the menu bar row. The dot is red with the number of
waiting agents while any agent is `blocked`, amber while any works, dim otherwise.
A click on it opens the panel; hovering the notch still does. Only its own 32 pt strip takes clicks.
- Nothing is drawn right of the notch, where the status icons and the "<<" overflow button live.
- App menus share the left side. A long menu runs up to the notch, and the mark sits above it, so it
  covers up to 32 pt of the last menu title's end, and clicks there open the panel. Upstream's wider ear
  did the same.
- Hidden while the panel is open, on a screen with no notch, and while the menu bar is hidden: when
  "always hide the menu bar" (`_HIHideMenuBar`) is on, or when a window covers the whole display, menu bar
  row included, which only full-screen apps and full-screen video do. It reads window bounds and layers
  only (`CGWindowListCopyWindowInfo`, no titles, no pixels), once a second and on every Space or app switch.
- Files: `Sources/HerdrNotch/LeftMark.swift` (new), `Window.swift` (`markTick`, `layoutForScreen`, `open`),
  `Tests/HerdrNotchTests/LeftMarkTests.swift`
- Check: `swift test` passes. The dot shows left of the notch; a click opens the panel; it is gone in a
  full-screen app.
