# PinchLaunchpad

[简体中文](README.zh-CN.md)

The classic macOS Launchpad, recreated natively, with the gestures working the way they used to.

macOS 26 replaced Launchpad with the "Apps" view. Several projects bring the grid back. PinchLaunchpad focuses on the part that is hardest to get right: the four- and five-finger gestures, including how they share the trackpad with the system's Show Desktop gesture.

## Why this one

On the original Launchpad the gestures were layered:

1. Pinch with thumb and three or four fingers: Launchpad opens.
2. Spread: Launchpad closes and you are back at your windows. Nothing else moves.
3. Spread again: the windows slide away and the desktop shows.

A third-party app cannot get step 2 for free. macOS still recognises the spread while the grid is open and starts Show Desktop underneath it, so closing the launcher also throws your windows off screen. The workaround documented elsewhere is to turn Show Desktop off in System Settings, or to close the launcher with a different gesture.

PinchLaunchpad keeps Show Desktop on and restores the layering. A spread inside the grid only closes the grid; the next spread shows the desktop; a pinch on the desktop brings the windows back instead of opening the grid. How this is done is described under [How it works](#how-it-works).

## Highlights

**Gestures like the original**

- Pinch to open with thumb plus three or four fingers. The grid scales and fades with your fingers, in both directions, and you can change your mind halfway
- Spread to close without triggering Show Desktop, with Show Desktop still enabled for the next spread
- Reading the trackpad needs no permission at all
- Two-finger swipe between pages

**Looks and behaves like the original**

- Full-screen grid over a blurred copy of your wallpaper
- The Dock is hidden while the grid is open. Right-click an empty area and untick **Hide Dock** to keep it visible; the grid then leaves room for it
- Pages, folders and search
- Drag to reorder, drag one app onto another to create a folder, rename folders in place
- Press and hold (or hold Option) to enter jiggle mode and move apps to the Trash
- Type to search, arrow keys to move, Return to launch, Esc to close

**Your old layout comes with you**

- If the old Launchpad database is still on disk, its pages, folders and order are imported on first launch. The original database is only read, never modified

**Small and native**

- Swift and AppKit, no third-party libraries, about 5,000 lines you can read in an afternoon
- Close to 0% CPU while idle
- No network access, no analytics
- SIP stays on and no system files are modified
- Starts at login
- English and Simplified Chinese

## How it compares

Based on the documentation of other open-source Launchpad replacements as of December 2026. They change quickly, so check them yourself.

| | Common in other replacements | PinchLaunchpad |
| :--- | :--- | :--- |
| Opening | Hotkey, hot corner or Dock icon. Pinch support, where offered, is often marked experimental, relies on a bundled multitouch library, or asks for Input Monitoring | Pinch is the primary way in. No library, no permission |
| Closing with a spread | Conflicts with Show Desktop. The advice is to disable Show Desktop or close with another gesture | Works with Show Desktop left on: first spread closes, second spread shows the desktop |
| Customisation | Settings for grid size, icon size, hot corners, shortcuts | One option (hide or keep the Dock). Otherwise it looks and behaves like the original and that is the whole design |
| Installation | A download or a Homebrew cask | A prebuilt app that is not notarized, so the first launch has to be allowed by hand; or build from source |

If you want a configurable launcher with many options and a ready-made installer, [LaunchNext](https://github.com/RoversX/LaunchNext) is the most complete project I know of. If what you miss is the original gesture behaviour, that is what PinchLaunchpad is for.

## Requirements

- Apple Silicon Mac with a built-in trackpad or a Magic Trackpad
- Developed and tested on macOS 27.3 only. Other versions, including macOS 26, are untested
- Building from source needs the Xcode Command Line Tools (`xcode-select --install`)

## Install

### Download the prebuilt app

1. Download `PinchLaunchpad-x.y.z.zip` from the [Releases](https://github.com/michaelnightly/PinchLaunchpad/releases/latest) page, unzip it and drag PinchLaunchpad into the Applications folder.
2. Double-click it. The app is not notarized by Apple, so macOS says it cannot be verified and refuses to open it. This is expected.
3. Open System Settings > Privacy & Security, find the message about PinchLaunchpad near the bottom of the page, click "Open Anyway" and confirm. From then on it opens normally.

Steps 2 and 3 can be replaced by one command in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/PinchLaunchpad.app
```

Every release lists a SHA-256 checksum for the download. If you would rather not allow an app that is not notarized, build it yourself as described below.

### Build from source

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
- Leave **Show Desktop** on.

## Optional permission: an instant close

Without any permission, PinchLaunchpad lets macOS start pushing the windows, moves them back behind the blurred background, and only then reveals them. Closing with a spread takes about 0.3 s longer this way. Closing with a click, Esc or by launching an app is not affected.

To remove that pause, the app can swallow the system gesture while the grid is on screen. On macOS 27.3 this requires adding PinchLaunchpad under System Settings > Privacy & Security > System & App Protection Override. Things to know before you grant it:

- macOS shows a long warning, because this permission technically allows an app to observe and control all input. PinchLaunchpad uses it for one thing: dropping the system pinch and spread gesture events while the grid is visible. The code is in [`GestureTap.swift`](Sources/PinchLaunchpad/GestureTap.swift).
- The prebuilt app is signed with the same certificate in every release. The grant follows the certificate, so it does not have to be granted again after an update.
- When you build from source, the default ad-hoc signature ties the grant to the exact binary, so it has to be granted again after every rebuild. To avoid this, build with your own code-signing certificate (a self-signed one created in Keychain Access is enough): put its name in a `.signing-identity` file in the project root, or set `SIGN_IDENTITY` when building. The grant then follows the certificate and survives rebuilds. Keep the certificate's private key safe, since anything signed with it inherits the grant.
- If the interception ever fails, the app notices and falls back to the method above.

## How it works

- Raw touches are read through the private `MultitouchSupport` framework. Gesture recognition is done in the app, which is why the animation can follow your fingers.
- Before the grid covers the screen, the app records where every window is. After a spread it compares positions against that record, so it knows whether macOS pushed the windows and when they are back in place.
- Show Desktop is toggled through the private `CoreDockSendNotification` call when the app has to undo it.
- The optional interception is a `CGEventTap` on the Dock gesture events, active only while the grid is visible.

These are private interfaces. They can change in any macOS update, and they rule out the Mac App Store.

## Command line

A running instance accepts commands, which is useful for binding a hotkey with another tool:

```bash
/Applications/PinchLaunchpad.app/Contents/MacOS/PinchLaunchpad --cmd toggle
```

`show`, `hide`, `dock:hide` and `dock:show` are also available, as are `login:on` and `login:off` to turn launch at login on or off.

## Files

- Layout: `~/Library/Application Support/PinchLaunchpad/layout.json`
- Gesture log: `~/Library/Logs/PinchLaunchpad-gesture.log`

## Known limitations

- Only verified on one machine (14-inch MacBook Pro, single display)
- Intel Macs are not supported by the build script
- No settings window
- The prebuilt app is not notarized by Apple, so the first launch has to be allowed by hand

Bug reports with the gesture log attached are welcome.

## Support

PinchLaunchpad is free. If it gave you your Launchpad back and you want to say thanks:

| Alipay | WeChat Pay |
| :---: | :---: |
| <img src="docs/sponsor/alipay.jpg" width="220" alt="Alipay QR code"> | <img src="docs/sponsor/wechat.jpg" width="220" alt="WeChat Pay QR code"> |

## License

GPL-3.0. See [LICENSE](LICENSE).

PinchLaunchpad is an independent project and is not affiliated with or endorsed by Apple. Launchpad and macOS are trademarks of Apple Inc.
