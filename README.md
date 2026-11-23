# Afar

A minimal VNC client for iPhone and iPad, designed for the iPhone Duo. SwiftUI on
top of [RoyalVNCKit](https://github.com/royalapplications/royalvnc).

## Design

The [remote-desktop library design](docs/design/README.md) describes the planned
shared Rust engine for Afar, starting with iOS and macOS. The
[build order](docs/design/README.md#what-order-to-build-this-in) pairs each
library increment with a working app feature or a new connection.

## Build

The Xcode project is generated from `project.yml`:

```sh
xcodegen generate
open VNC.xcodeproj
```

The launch animation is a Metal shader, so Xcode needs its Metal Toolchain component:

```sh
xcodebuild -downloadComponent MetalToolchain
```

## App icons

The [icon source and export recipe](design/app-icons/README.md) recreate all five Home Screen icons and their Settings previews. The launch screen redraws the chosen icon from the same recipe and animates it.

## Controls

| Gesture | Action |
| --- | --- |
| Drag | Move the pointer |
| Tap | Left click (tap twice to double-click) |
| Two-finger tap | Right click |
| Long-press, then drag | Left-button drag |
| Two-finger drag | Scroll |
| Pinch | Zoom; the view follows the pointer |

The bottom bar toggles the keyboard, holds one-shot modifiers (⌃ ⌥ ⌘ ⇧) for
the next key, and has a menu of common hotkeys and Disconnect.

## Test

`e2e/test.sh` starts an x11vnc server with Xvfb and xterm in Docker on
`localhost:5901`, plus a simulated Apple Remote Desktop authentication server on
`localhost:5902`. It runs the unit and end-to-end suites on a booted simulator.
The end-to-end suite is skipped when run without it.
