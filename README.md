# Mac XR Display

A menu-bar app for macOS that turns a pair of XREAL glasses into a head-tracked, multi-monitor
workspace. It adds virtual displays to your Mac, and the glasses show them as screens that hang in
space around you.

## What you get

- Up to several virtual monitors, arranged in a row, a grid or one ultra-wide curved panel.
- Screens that stay fixed in the room as you turn your head, with several follow behaviours.
- Your cursor and keyboard focus can follow wherever you look.
- Optional privacy mode that blacks out the Mac's own screen while the glasses are on.
- Windows are remembered per screen and restored after unplugging, sleep or a restart.
- Text-oriented rendering: lens-distortion correction, subpixel filtering and sharpening.

## Requirements

| Item | Needed |
| --- | --- |
| Mac | macOS 14 or newer, with Metal graphics |
| Glasses | XREAL Air, Air 2, Air 2 Pro, Air 2 Ultra or Aura (XREAL One models are not supported). Aura support is new and only checked on one unit: tracking and axes work, panel size and field of view are estimates. |
| Cable | A USB-C cable and port that carry video |
| Permissions | Screen Recording (required); Accessibility (optional, for window restore and focus) |

## Getting started

1. Get the app (see [Download](#download) or [Building](#building)), then open it. It lives in the menu bar.
2. Plug in the glasses. If macOS offers mirror or extend, either is fine; the app switches the
   glasses to extended itself.
3. Grant Screen Recording when asked. The setup assistant walks through the rest.
4. Drag a window off the edge of your Mac screen (the top, by default) onto a glasses screen.
5. Look straight ahead and press **⌃⌥R** to recenter.

## Download

**[Download the latest build](https://github.com/smootht2000/Mac-XR-Display/releases/download/latest/MacXRDisplay-macOS.zip)**
(always the newest build of `main`; the release page is [here](https://github.com/smootht2000/Mac-XR-Display/releases/tag/latest)).

1. Unzip the download and move `MacXRDisplay.app` to Applications.
2. The build is unsigned. On first launch use **System Settings → Privacy & Security → Open Anyway**,
   or run `xattr -dr com.apple.quarantine /Applications/MacXRDisplay.app`.
3. Allow **Screen Recording** when asked. Because each build is signed ad hoc, macOS asks again
   after you install a newer build.

GitHub rebuilds this automatically on every push to `main`, so the link may briefly point at the
previous build while a new one is running. Pushing a version tag such as `v1.0.2` also attaches the
zip to that version's release.

## Layouts and tracking modes

Pick a preset from the control panel, or set the screen count and rows yourself:
Single, Dual, Triple, Wide, Quad and Six.

| Mode | Behaviour |
| --- | --- |
| Anchored | Screens stay where you put them. |
| Smart | Screens hold still until you look past the edge, then the group drifts after you. |
| Follow | The chosen screen stays in front of you. |
| Locked | The whole workspace moves with your head. |

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌃⌥X | Open the control panel as a draggable floating window |
| ⌃⌥R | Recenter |
| ⌃⌥← / ⌃⌥→ | Previous / next screen |
| ⌃⌥F | Cycle tracking mode |
| ⌃⌥= / ⌃⌥- | Larger / smaller screens |
| ⌃⌥↑ / ⌃⌥↓ | Raise / lower screens |
| ⌃⌥[ / ⌃⌥] | Less / more curve |
| ⌃⌥, / ⌃⌥. | Rotate picture counter-clockwise / clockwise |
| ⌃⌥G | Toggle cursor-follows-gaze |
| ⌃⌥P | Toggle the Mac-screen privacy blackout |
| ⌃⌥T | Cycle subpixel text mode |

## Privacy blackout

Turn on **Settings → General → Black out the Mac's own screen** (or press ⌃⌥P). A black window covers
your Mac's displays while the glasses are showing the workspace. It ignores the mouse, so the
trackpad and keyboard still work. It is a cover, not a power-off, and it disappears when you take the
glasses off, unplug them or quit.

## Text clarity

- Match the screen resolution to the glasses. The default 1600×900 at about 33° of view is roughly one
  screen pixel per glasses pixel.
- HiDPI renders at twice the size and filters down: smoother, at some GPU cost.
- Subpixel mode should match your glasses' panel. A wrong choice shows coloured fringes on letters.
- Sharpening helps when a screen is scaled.

## Troubleshooting

| Symptom | Try |
| --- | --- |
| Glasses show a squashed copy of the Mac screen | The app isn't running; launch it. |
| Glasses not detected | Use a USB-C port directly on the Mac and the glasses' own cable. |
| Screens are black | Screen Recording permission is missing, or the app needs a relaunch after granting it. |
| Screens slowly drift | Press ⌃⌥R and hold your head still for a moment. |
| Screens lag on fast turns | Adjust prediction in Settings → Tracking. |
| Picture is split or limited to 60 Hz | The glasses are in side-by-side 3D mode; hold the brightness-up button again to leave it. |

Logs are in `~/Library/Logs/MacXRDisplay.log` and `~/Library/Logs/MacXRDisplay/`.

## Project layout

| Area | Location |
| --- | --- |
| Glasses USB protocol and sensor stream | `Sources/XRCore/` (`XRealProtocol`, `GlassesHIDService`; the Aura's network IMU stream is `AuraIMUStream`) |
| Orientation filtering and bias learning | `Sources/XRCore/OrientationFilter.swift` |
| Layout geometry and projection | `Sources/XRCore/SpatialMath.swift`, `Arrangement.swift` |
| Virtual displays and the helper that owns them | `Sources/MacXRDisplay/VirtualDisplays.swift`, `DisplayHost.swift` |
| Mirror/extend handling | `Sources/MacXRDisplay/DisplayConfigurator.swift` |
| Screen capture and rendering | `ScreenCapturer.swift`, `Renderer.swift`, `Compositor.swift` |
| Privacy blackout | `Sources/MacXRDisplay/PrivacyBlackout.swift` |
| Self-checks | `Sources/xrcheck/` |

## Building

Requires the Xcode command line tools.

```sh
./scripts/make-signing-cert.sh        # once: a stable local signing identity
./scripts/build-app.sh --install      # builds and copies to /Applications
```

Aura: its motion data is a TCP stream (port 52998) on the glasses' USB network link, not HID.
`scripts/aura-axis-probe.py` re-derives the sensor axes if a firmware ever changes them.

Development helpers:

```sh
swift build                                              # debug build
swift run xrcheck testdata/air2pro-calibration.json      # self-checks
swift run xrcheck live 20                                # live head-tracking stream
.build/debug/MacXRDisplay --preview                      # render into a window
```

## Acknowledgements

The glasses' USB protocol was worked out by the community in
[nrealAirLinuxDriver](https://gitlab.com/TheJackiMonster/nrealAirLinuxDriver). The private
`CGVirtualDisplay` declarations follow the approach used by
[DeskPad](https://github.com/Stengo/DeskPad).

## Origin and license

Mac XR Display is a fork of [XRealDesk](https://github.com/PlunderStruck/XRealDesk) by PlunderStruck,
which is released under the MIT license. This fork renames the project and adds a Mac-screen privacy
blackout, input hardening on the display-host socket and a rewritten README. The original copyright
notice is kept in [LICENSE](LICENSE).

Not affiliated with XREAL. "XREAL" and "Air" belong to their owner.
