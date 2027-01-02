# ScreenSalvage

A free menu bar app for a MacBook with a damaged screen. You mark the part of the panel that still works, and macOS puts the whole desktop (menu bar, Dock, windows, full-screen apps) inside it. The damaged strips stay black.

```
┌─────┬──────────────────────┐
│     │                      │
│dark │   your desktop       │
│     │                      │
├─────┴──────────────────────┤
│           dark             │
└────────────────────────────┘
```

Built for a 15-inch M4 MacBook Air with damage along the left and bottom edges. It works for damage on any edge.

## Install

1. Download `ScreenSalvage.dmg` from the [latest release](https://github.com/praxstack/ScreenSalvage/releases/latest), open it, and drag ScreenSalvage into Applications.
2. Open it. The download is not signed with an Apple developer account, so macOS refuses the first time. Go to System Settings, Privacy & Security, scroll to the line about ScreenSalvage and press **Open Anyway**. You do this once.

It needs macOS 15 or later, on Apple silicon or Intel. So far it has run only on macOS 27.3 on an M4 MacBook Air: the Intel build and older macOS versions are untested. Or build it yourself; see [Build](#build).

## Use it

1. Open `ScreenSalvage.app`. The crop screen appears.
2. Drag the amber frame over the working part of the screen, the way you crop a photo. Drag a corner or an edge, drag inside to move the frame, or drag on the dark area to draw a new one. The model desktop inside the frame shows where the menu bar and Dock will sit.
3. Press **Use This Area**.
4. The first time, macOS asks for two permissions (see below).
5. A box asks "Can you see the whole desktop?". Press **Keep It**. If you do nothing for 15 seconds, the Mac goes back to its full screen.

After that, ScreenSalvage switches on whenever you open it. Its menu bar icon has **Turn Off**, **Adjust Area**, **Text Size** and **Start at Login**.

### The camera

You can take the frame right up to the top edge, beside the camera. The camera then sits in front of a piece of the menu bar, and macOS does not know that. ScreenSalvage keeps that piece empty: menu bar icons stop where the camera starts and carry on where it ends. The same gap shows in the menu bar of other monitors. **Keep Icons Clear of the Camera** in the menu switches this off. When an icon on the right grows, a timer for example, the app needs a few seconds to move the others clear again. The gap takes room, so macOS may fold more icons away behind its own Show Hidden Menu Bar Items arrows.

If the frame's top edge is above the camera housing, part of the menu bar ends up behind the camera. The crop screen outlines the housing and says so. Click the note and the frame moves below it.

**⌃⌥⌘ Esc switches it off (or on) from anywhere**, even if you cannot see the screen.

## Permissions

| Permission | Why |
| --- | --- |
| Screen & System Audio Recording | To redraw the desktop inside the frame. The picture stays in memory on this Mac. Nothing is saved or sent. |
| Accessibility | To move windows that were already open into the frame, and macOS password boxes that open outside it. Optional, but without it those windows stay hidden until you switch off, and a password box can cover the pointer. It is also needed to show windows that hide from screen capture. |

## What keeps it safe

- The display change is made "for this app only". macOS undoes it when ScreenSalvage quits or crashes.
- A new layout must be confirmed within 15 seconds, or it is reverted.
- If no picture arrives within 6 seconds of switching on, it reverts.
- It switches off while the screen is locked or the Mac sleeps, and back on afterwards. The lock screen always uses the full panel.
- No network access, no telemetry, no paid parts.

## What it survives

| Event | What happens |
| --- | --- |
| Restart, shutdown, power cut, logout | Once you have confirmed a layout, ScreenSalvage sets itself to start at login (through a launchd agent, the macOS service that starts programs). After you log in it switches the working area back on. Switch this off with **Start at Login** in the menu. |
| The app crashes or is killed | macOS puts the full screen back at once. launchd starts the app again, at once or within ten seconds, and it switches back on. |
| The app freezes | A watchdog inside the app notices after 15 seconds and ends the process, which leads to the row above. |
| Switching on fails | It tries again after 4 seconds and after 12 seconds before it tells you. |
| It keeps dying | After three unclean stops or three failed starts within ten minutes it stays off and says so, so the screens do not keep flipping. |
| Sleep, lock, another user's session | It switches off for the duration and back on afterwards. This holds when only the displays sleep too: that is a reason to wait and is never counted as a failure. |
| A monitor is plugged in or pulled out | It plans the layout again around the new set of displays. |
| The picture is stopped from the macOS screen sharing menu | It switches off and comes back after 10 seconds, unless you press **Stay Off**. If you stop it again within a minute, it stays off. |
| A still screen | macOS sends no pictures while nothing changes. The app asks for a sign of life before it treats the stream as dead. |
| You quit it from the menu | It stays quit until you open it again or log in again. |

The login window and the lock screen are drawn by macOS before any app runs, so they use the full panel.

## Build

```sh
swift test                 # unit tests: geometry, layout planning, retry and restart rules
./scripts/build-app.sh     # makes build/ScreenSalvage.app, signed
./scripts/smoke.sh         # live checks on the real screen, about five minutes
./scripts/make-dmg.sh      # makes dist/ScreenSalvage.dmg for other Macs
```

`smoke.sh` switches the real displays on and off and prints what it saw for each check: the layout while on, the layout after a `kill -9`, the exit code of a frozen app, the retry times. Quit ScreenSalvage before you run it. `SMOKE_IGNORE_LOCK=1 ./scripts/smoke.sh` runs it behind a locked screen: that skips the two checks that need a visible desktop (the stop shortcut and the still screen) and adds one that lets the displays fall asleep and wakes them. `smoke.sh --agent` checks the installed app instead: that launchd runs it, restarts it after a kill, and leaves it alone after a clean quit.

No Mac at hand? Every pull request and every push to `main` is tested and built on GitHub's Macs (macOS 15 and macOS 27) by [`mac.yml`](.github/workflows/mac.yml), with the DMG attached to the run under **Actions → Mac build → Artifacts**. The live checks in `smoke.sh` still need a real MacBook, because those Macs have no built-in display.

Needs Xcode 16 or later. The script signs with your Apple Development identity if you have one, so macOS keeps the permissions across rebuilds.

`build/ScreenSalvage.app/Contents/MacOS/ScreenSalvage --probe` prints the layout it would apply and changes nothing.

`/Applications/ScreenSalvage.app/Contents/MacOS/ScreenSalvage --login on` switches Start at Login on without the menu, `--login off` switches it off, and `--login status` shows it.

To check a change on the real screen without touching your own settings:

```sh
build/ScreenSalvage.app/Contents/MacOS/ScreenSalvage --test --on --no-confirm \
  --margins 336,0,64,560 --text-size 2 --auto-quit 15
```

It switches on for 15 seconds, prints each step, and quits. `--margins` is left, right, top, bottom in panel pixels. `--text-size` is 0, 1 or 2. In a `--test` run, `kill -USR1` and `kill -USR2` stand in for locking and unlocking the screen, `kill -HUP` freezes the app for a minute, and `--fail-first N` makes the first N attempts to switch on fail. The same lines go to `~/Library/Logs/ScreenSalvage.log`.

## How it works

| Step | What happens |
| --- | --- |
| 1 | The app creates a virtual display the size of the working area and makes it the main display. |
| 2 | The real panel is parked so it touches the virtual desktop only at a corner. The pointer cannot cross onto it. |
| 3 | A black window covers the real panel and shows a live picture of the virtual desktop in the working rectangle. |

Terms used above:

- **Virtual display**: a monitor that exists only in software. macOS lays out the desktop on it as it would on a real one.
- **Working area**: the rectangle of the panel you framed on the crop screen.
- **Text Size**: how many points of desktop fit in the working area. "Larger" maps one point to exactly two panel pixels and is the sharpest. "More Room" fits a third more in each direction.

## Limits

- The login window and lock screen use the full panel. This app cannot change that.
- While it is on, macOS shows its screen-recording indicator, and asks now and then whether to keep allowing it.
- The gap for the camera moves menu bar icons only. An app with a very long row of menus can still run behind the camera.
- Some windows hide from screen capture, such as the browser window in which you log in for Claude. The picture cannot include them, so ScreenSalvage puts the real window in the working area instead. It stays hidden from screenshots and recordings. It looks a little larger than the rest and stays in front of other windows until you close or minimize it. If an app does not let its window be moved, ScreenSalvage tells you to switch to the full screen.
- Copy-protected video (some streaming services) may show as a black rectangle, because macOS keeps it out of every screen capture. Play it on an external monitor, or switch ScreenSalvage off for the film. Not tested here.
- ⌘⇧3 saves an extra picture, of the panel itself.
- A menu that a window hidden from screen capture opens near the edge of the working area can be cut off there, because macOS places it and ScreenSalvage cannot move it. Move the window away from the edge to see all of it.
- It depends on `CGVirtualDisplay`, a part of macOS that Apple does not document and could change.
- Run only one app of this kind at a time. ScreenSalvage refuses to switch on while its sibling, ScreenSalvage CX, has its desktop on.

## Remove it

Untick **Start at Login** in the menu, quit, and move the app to the Trash. Settings are in `~/Library/Preferences/local.screensalvage.app.plist` and the log in `~/Library/Logs/ScreenSalvage.log`.

## Credit

The virtual display approach follows [DeskPad](https://github.com/Stengo/DeskPad) (MIT). ScreenSalvage is MIT licensed; see `LICENSE`.
