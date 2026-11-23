# Afar

A minimal VNC client for iPhone and iPad, designed for the iPhone Duo. SwiftUI on
top of [RoyalVNCKit](https://github.com/royalapplications/royalvnc), with a shared
[Rust library](rust/afar/src/lib.rs) for connection addresses, Mac screen updates, and remote input.

Tap a link such as `vnc://mini.local:5901` to review the host in Afar, then tap
**Connect**. During a session, canceling the review returns to your desktop.
You can also enter the address directly. The default port is 5900. Enter
credentials in the login fields. Links with credentials, paths, queries or
fragments are rejected (a single trailing slash is accepted).

## Watch a Mac on your tailnet

Enable Screen Sharing on the Mac and connect both devices to Tailscale. Enter the
Mac’s MagicDNS name or tailnet IP in Afar and tap **Control Mac**. At **Confirm
Mac**, compare the peer address with that Mac’s address in Tailscale, then use a
Mac account allowed to control the screen. Drag one finger to move the pointer,
tap to click, and use the keyboard button to type into the focused remote field.
You can enter the console password this way after the Screen Sharing login.
If the desktop goes quiet, Afar asks the host for one pixel. If that request
goes unanswered, Afar resends its display encodings once to wake a sleeping Mac
display. If the Mac still hasn’t replied, Afar shows **Checking connection**
and pauses input. Controls resume when the host replies. If it stays silent, **Connection lost** offers a fresh connection.
Open the hotkeys menu to disconnect. **Watch Desktop** opens a view-only Rust
session. **Connect** opens the existing RoyalVNCKit client.

The Rust viewer uses a TCP socket bound to an Apple VPN tunnel with tailnet
addresses. The account login uses Apple security type 30 with the 1024-bit group
observed on the mini. Type 30 encrypts the login credentials. Tailscale protects screen traffic and keyboard and pointer events. The user confirms the VPN and peer identity. Rust requests Raw
32-bit pixels, applies incremental rectangles and supports desktop size changes
up to 8,847,360 pixels. Unsupported configurations surface a connection error.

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

Run the Rust unit tests with `cargo test --locked --manifest-path rust/afar/Cargo.toml`.

`e2e/test.sh` starts an x11vnc server with Xvfb and xterm in Docker on
`localhost:5901`, plus a simulated Apple Remote Desktop authentication server on
`localhost:5902`. It runs the unit, session and URL-opening UI suites on a booted simulator.
Running tests directly in Xcode skips the cases that require those servers.

### Local interactive desktop

Run `docker compose -f e2e/compose.yml up -d --build --wait`. The iOS simulator
can reach the Xvfb desktop and its terminal at `127.0.0.1:5903` with **Control Mac** using the fixture
account login in `e2e/test.env`. The fixture performs the type 30 handshake and
bridges the authenticated stream to x11vnc. Port 5901 serves
the same display with a classic VNC password. Both ports are published on host
loopback. Use `docker compose -f e2e/compose.yml down` to stop the desktop.

To try the simulator acceptance scenario manually, type `afar-input-check` in
the remote terminal. Click the masked field, type the sample shown on screen,
and press Return. Drag, right-click, and scroll as prompted. Escape closes the
check and returns to the terminal. The UI test samples the resulting desktop colors. On iPhone it uses trackpad
gestures. On iPad it also exercises XCTest’s mouse and wheel events. The fixture uses an X11 window in
place of the macOS lock screen.
