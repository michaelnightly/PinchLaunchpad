# PinchLaunchpad

[简体中文](README.zh-CN.md)

A native recreation of the classic macOS Launchpad, opened and closed with the same four- or five-finger trackpad gestures the original used.

macOS 26 replaced Launchpad with the "Apps" view. PinchLaunchpad brings back the full-screen grid, and it also restores the original layering of the gestures: pinch to open, spread once to return to your windows, spread again to show the desktop.

## Features

- Full-screen app grid over a blurred wallpaper, with pages, folders and search
- Pinch with thumb and three or four fingers to open; the animation follows your fingers
- Spread to close. The system "Show Desktop" gesture stays enabled and only fires on the next spread
- Drag to reorder, drag one app onto another to make a folder, rename folders
- Press and hold to enter jiggle mode and move apps to the Trash
- Type to search, arrow keys to move, Return to launch, Esc to close
- Imports the page and folder layout of the old Launchpad when its database is still on disk
- Starts at login and stays close to 0% CPU while idle
- English and Simplified Chinese interface
- Written in Swift and AppKit with no third-party dependencies. SIP stays on and no system files are modified

## Requirements

- Apple Silicon Mac with a built-in trackpad or a Magic Trackpad
- Developed and tested on macOS 27.3 beta only. Other versions, including macOS 26, are untested
- Xcode Command Line Tools to build (`xcode-select --install`)

## Install

There is no prebuilt download yet. Build from source:

```bash
git clone https://github.com/michaelnightly/PinchLaunchpad.git
cd PinchLaunchpad
./scripts/build.sh --install
open /Applications/PinchLaunchpad.app
```

The app has no Dock icon and no menu bar item. Opening it again while it is running toggles the grid, so you can also keep it in the Dock and click it.

## System settings

In System Settings > Trackpad > More Gestures:

- Turn **off** the system gesture that opens "Apps" (the pinch with thumb and three fingers). Otherwise both will open.
- Leave **Show Desktop** on. PinchLaunchpad is designed to work with it.

## Optional permission: cleaner close

While the grid is open, macOS still sees your spread gesture and starts pushing the windows underneath aside. Without any permission, PinchLaunchpad detects this and moves the windows back before revealing them, which costs about 0.3 s when closing with a spread.

To remove that pause, the app can swallow the system gesture while the grid is on screen. On macOS 27.3 this requires adding PinchLaunchpad under System Settings > Privacy & Security > System & App Protection Override. Things to know before you grant it:

- macOS shows a long warning, because this permission technically allows an app to observe and control all input. PinchLaunchpad uses it for one thing: dropping the system pinch/spread gesture events while the grid is visible. The code is in `Sources/PinchLaunchpad/GestureTap.swift`.
- With the default ad-hoc signature the grant is tied to the exact binary, so it has to be granted again after every rebuild. Set `SIGN_IDENTITY` to your own certificate when building to avoid this.
- If you do not grant it, everything still works, with the short pause described above.

## How it works

- Raw touches are read through the private `MultitouchSupport` framework, which needs no permission.
- Show Desktop is toggled through the private `CoreDockSendNotification` call when the app has to undo or trigger it.
- The optional interception is a `CGEventTap` on the Dock gesture events.

These are private interfaces. They can change in any macOS update, and they rule out the Mac App Store.

## Command line

A running instance accepts commands, which is useful for binding a hotkey with another tool:

```bash
/Applications/PinchLaunchpad.app/Contents/MacOS/PinchLaunchpad --cmd toggle
```

`show` and `hide` are also available.

## Files

- Layout: `~/Library/Application Support/PinchLaunchpad/layout.json`
- Gesture log: `~/Library/Logs/PinchLaunchpad-gesture.log`

## Known limitations

- Only verified on one machine (14-inch MacBook Pro, single display)
- Intel Macs are not supported by the build script
- No settings window yet

## License

GPL-3.0. See [LICENSE](LICENSE).

PinchLaunchpad is an independent project and is not affiliated with or endorsed by Apple. Launchpad and macOS are trademarks of Apple Inc.
