# Mac XR Display

A menu-bar app for macOS that turns a pair of XREAL Air or Aura glasses into a head-tracked, multi-monitor
workspace. It adds virtual displays to your Mac, and the glasses show them as screens that hang in
space around you.

## What you get

- Up to several virtual monitors, arranged in a row, a grid or one ultra-wide curved panel.
- Screens that stay fixed in the room as you turn your head, with several follow behaviours.
- Your cursor and keyboard focus can follow wherever you look.
- Aura only, experimental: move the cursor and click with your hand through the glasses' camera ([Hand control](#hand-control-aura-experimental)).
- Optional privacy mode that blacks out the Mac's own screen while the glasses are on.
- Windows are remembered per screen and restored after unplugging, sleep or a restart.
- Text-oriented rendering: lens-distortion correction, subpixel filtering and sharpening.

## Requirements

| Item | Needed |
| --- | --- |
| Mac | macOS 14 or newer, with Metal graphics |
| Glasses | XREAL Air, Air 2, Air 2 Pro, Air 2 Ultra or Aura (XREAL One models are not supported). See [XREAL Aura](#xreal-aura) for what is and isn't checked. |
| Cable | A USB-C cable and port that carry video |
| Permissions | Screen Recording (required); Accessibility (optional, for window restore and focus; required for hand control); Camera (only for hand control) |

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

## XREAL Aura

Aura support is **experimental** and has only been tried on one unit.

- Plug the glasses straight into the Mac with their own USB-C cable; the compute puck isn't needed.
- Head tracking works at about 1000 Hz. The Aura sends its motion data over a USB network link
  (TCP port 52998), not HID like the Air, so macOS lists two extra "XREAL AURA" network adapters.
  Leave them alone.
- The Aura's factory calibration isn't readable over HID, but its control channel (TCP port 52999 on the
  same USB network link) serves it. On connect the app turns **Spatial Anchor off** (it hurts head tracking)
  and reads the calibration, which gives the real IMU-to-display tilt, the gyro scale and the lens focal length.
  Until it arrives, a 14.5° mount pitch estimate is used (`XR_AURA_MOUNT_PITCH` overrides it). Lens-distortion
  correction stays off: the calibration has no distortion map the app can use.
- Not yet checked on the glasses: whether the screens now sit level when you look straight ahead (the
  sensor read 20-25° off level before the mount correction), whether the control-channel messages are accepted
  by your firmware, and the picture on the Aura's 1920×1200 panel.
- If the screens look tilted or turn the wrong way, run `scripts/aura-axis-probe.py` while wearing
  the glasses and include its output in an issue.

## Hand control (Aura, experimental)

Turn on **Your hand drives the Mac** in Settings. The app opens the glasses' camera (only that one, never the
Mac's own) and uses macOS's hand-pose detection: move your hand to move the cursor like a trackpad in the air,
pinch thumb and index finger to click, pinch and move to drag. It needs Camera and Accessibility permission, and
Aura firmware 16.1.03 or older (newer firmware turns the camera off for hosts). It has not been tried on
hardware: the log lists the cameras it sees if it can't find the glasses', and prints the camera frame rate
and how often a hand was seen every 10 seconds.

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
| Aura: "couldn't reach the motion stream" | Wait a few seconds after plugging in and let the app retry; if it persists, replug the glasses. |
| Aura: screens tilted | Set `XR_AURA_MOUNT_PITCH` (degrees, try `-14.5`) until the factory calibration is read; the log says whether it was ("Aura factory calibration …"). |
| Aura: head tracking drifts | The log should say "Spatial Anchor is off". If it says it is still on, or the control channel couldn't be reached, replug the glasses. |
| Hand control: "no XREAL camera found" | The log lists the cameras macOS sees. Aura firmware 16.1.04 and newer turn the camera off for hosts; check Camera permission too. |
| Screens are black | Screen Recording permission is missing, or the app needs a relaunch after granting it. |
| Screens slowly drift | Press ⌃⌥R and hold your head still for a moment. |
| Screens lag on fast turns | Adjust prediction in Settings → Tracking. |
| Picture is split or limited to 60 Hz | The glasses are in side-by-side 3D mode; hold the brightness-up button again to leave it. |

Logs are in `~/Library/Logs/MacXRDisplay.log` and `~/Library/Logs/MacXRDisplay/`.

## Project layout

| Area | Location |
| --- | --- |
| Glasses USB protocol and sensor stream | `Sources/XRCore/` (`XRealProtocol`, `GlassesHIDService`; the Aura's network IMU stream is `AuraIMUStream`, its control channel and factory calibration are `AuraControl`) |
| Hand control | `Sources/MacXRDisplay/HandTracker.swift` |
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

Aura: its motion data is a TCP stream (port 52998) and its control channel is port 52999, both on the glasses' USB network link, not HID.
`scripts/aura-axis-probe.py` re-derives the sensor axes if a firmware ever changes them.

Development helpers:

```sh
swift build                                              # debug build
swift run xrcheck testdata/air2pro-calibration.json      # self-checks
swift run xrcheck live 20                                # live head-tracking stream
.build/debug/MacXRDisplay --preview                      # render into a window
```

## Acknowledgements

The Air's USB protocol was worked out by the community in
[nrealAirLinuxDriver](https://gitlab.com/TheJackiMonster/nrealAirLinuxDriver). The Aura's motion
stream was decoded from a live capture for this project; XREAL has not documented it. The Aura's control channel (Spatial Anchor, factory calibration) and its mount and optics figures follow the work of the [pocket-xr](https://github.com/pocket-xr/pocket-xr) project. The private
`CGVirtualDisplay` declarations follow the approach used by
[DeskPad](https://github.com/Stengo/DeskPad).

## Origin and license

Mac XR Display is a fork of [XRealDesk](https://github.com/PlunderStruck/XRealDesk) by PlunderStruck,
which is released under the MIT license. This fork renames the project and adds a Mac-screen privacy
blackout, input hardening on the display-host socket and a rewritten README. The original copyright
notice is kept in [LICENSE](LICENSE).

Not affiliated with XREAL. "XREAL" and "Air" belong to their owner.
