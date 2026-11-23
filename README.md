# Afar

A minimal VNC client for iPhone and iPad, designed for the iPhone Duo. SwiftUI on
top of [RoyalVNCKit](https://github.com/royalapplications/royalvnc), with a shared
[Rust library](rust/afar/src/lib.rs) for connection addresses.

Tap a link such as `vnc://mini.local:5901` to review the host in Afar, then tap
**Connect**. During a session, canceling the review returns to your desktop.
You can also enter the address directly. The default port is 5900. Enter
credentials in the login fields. Links with credentials, paths, queries or
fragments are rejected (a single trailing slash is accepted).

## Design

The [remote-desktop library design](docs/design/README.md) describes the planned
shared Rust engine for Afar, starting with iOS and macOS. The
[build order](docs/design/README.md#what-order-to-build-this-in) pairs each
library increment with a working app feature or a new connection.

## Build

Install a stable Rust toolchain with rustup. On an Apple silicon Mac, these
commands install the iPhone and Simulator targets and generate the Xcode project.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
xcodegen generate
open VNC.xcodeproj
```

For an Intel simulator slice, also install `x86_64-apple-ios`. The Xcode build
phase compiles and links Rust for the selected destination.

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

Run the portable parser tests with `cargo test --locked --manifest-path rust/afar/Cargo.toml`.

`e2e/test.sh` starts an x11vnc server with Xvfb and xterm in Docker on
`localhost:5901`, plus a simulated Apple Remote Desktop authentication server on
`localhost:5902`. It runs the unit, session and URL-opening UI suites on a booted simulator.
Running tests directly in Xcode skips the cases that require those servers.
