# Afar

Afar lets you use a remote computer from your iPhone, iPad or Mac. All three
use the [Afar Rust library](rust/afar/src/lib.rs) for screen sharing and input.

## Use Afar on iPhone and iPad

1. Enable Screen Sharing on the remote Mac, or enable a compatible VNC server on another computer.
2. Tap **Add Computer**, enter its hostname or IP address, and optionally give it a name. To save a login now, enter the username if the computer uses one, turn on **Save password**, and enter the password. Choose **Save and Connect** to open it now, or **Save** to add its row for later. A `vnc://office.local:5901` link opens an address review. Afar adds the computer when you trust its host key, choose to save its login at sign-in, or first reach its desktop. The default port is 5900.
3. Check the address and, when offered, verify the Mac’s host key with its owner. Sign-in fills in the saved login. You can also enter or update the password here and choose **Save password** to keep it in this device’s Keychain. A trusted Mac with a matching key and saved login opens directly the next time you tap its row. Legacy connections still ask you to check the peer and sign in.
4. Tap the pencil beside a computer to edit its details, add or replace its password, or forget it. Turning off password saving or forgetting the computer deletes its saved password. When upgrading from the last-address version, Afar imports the last address and username and clears the passwords that version saved automatically.

Drag one finger to move the pointer, tap to click, and tap the keyboard button
to type. Open the ellipsis menu to disconnect. Opening a connection link during
a session lets you review the new address before switching computers.

Afar uses your device’s network connection. Standard VNC screen and input
traffic requires a trusted network or an encrypted tunnel for privacy.
When a Mac offers Apple’s RSA-SRP login, Afar displays its host key for verification
and requests a protected virtual display. The physical display can go dark.

## Use Afar on macOS

Click **Add Computer** to save a name, address, and optional login. **Save and Connect**
opens the desktop immediately. Click a saved computer to reconnect or its pencil to
edit or forget it. Afar imports the last address from earlier Mac versions.
Opening a `vnc://` link lets you review the destination before connecting.

Check the peer address and verify a new Mac host key with its owner. **Save password**
stores the login in your Mac’s Keychain. Afar can then sign in automatically when the
key matches. For standard VNC, confirm the address and sign in on each visit.

Click inside the desktop to use your mouse, trackpad and keyboard.
The **Hotkeys** menu sends shortcuts to the remote desktop, including Command-W
and Command-Q. Pressing those shortcuts on your keyboard closes the local window
or quits Afar. Closing the window or choosing **Disconnect** ends the session.
In Settings you can choose how long to keep a background connection.

## Apple High Performance

Both apps negotiate Apple video automatically and request one SDR virtual display
sized for the desktop area of the current window. Afar requests up to 2× backing
scale, with at most 2880 pixels on the longest side and 8,294,400 pixels total.
For example, a 16:9 window can request up to 2880 × 1620. If window geometry
is unavailable at sign-in, Afar starts at 1280 × 720. The host chooses the actual mode. The viewer fits the current frame
immediately and keeps the same session while negotiating supported live changes.

Afar owns RSA-SRP, protected control, virtual-display requests, SRTP and HEVC
packet assembly in Rust. The Apple viewer passes the compressed video to
VideoToolbox. On Linux, enable the `linux-ffmpeg` Cargo feature for the
libavcodec software decoder. A Rust application can also consume the compressed
video directly. The first profile delivers video and input. Audio playback is
a later increment.

In an interactive High Performance session, the host sends cursor shapes and
hotspots separately from video. The Mac uses its system pointer and the touch
clients move a local cursor over the desktop. [Implementation and locked-Mini measurements](docs/design/APPLE.md#how-the-high-performance-cursor-works)

The headless Rust example accepts a numeric peer, a previously verified RSA
host-key fingerprint, and a username. It reads the password from standard input
and writes Annex B HEVC to standard output. The `identify` subcommand prints
the fingerprint over the selected tailnet route. Verify the fingerprint through
a trusted channel before supplying credentials. The Linux decoder needs the
FFmpeg development libraries for avcodec, avformat, avutil and swscale, plus
pkg-config and libclang to build the bindings.

```sh
cargo build --manifest-path rust/afar/Cargo.toml --locked --release \
  --features linux-ffmpeg --example apple-desktop
```

The local test server generates a moving HEVC 4:4:4 pattern. A protected pointer
press changes the pattern to green. The Linux check verifies the resulting
pixels through the crate's public decoder. Run `e2e/test-apple-media.sh` on
Linux with Python cryptography, OpenSSL 3 and an FFmpeg build with libx265.
For Apple app UI tests, run `e2e/apple_media_fixture.py --port 15940 --strips 4`
and set `TEST_RUNNER_AFAR_MEDIA_FIXTURE_PORT=15940` on the test run.
To check adaptive geometry, set `SIMULATOR_UDID` to a booted iPhone and run
`e2e/test-display-continuity.sh` after generating the Xcode project. The peer
refuses replacement connections and checks the coordinates before returning the
green frame. `AFAR_RESIZE_POLICY` selects `accept`, `clamp`, `late`, `pause` (a 17-second encoder stall), or `ignore`.

A native Linux viewer needs a return path to its fixed UDP media port.
Use `--move-pointer` on the headless example to exercise input without clicking
or typing. [Apple compatibility and device validation](docs/design/APPLE.md)

## Design

The [remote-desktop library design](docs/design/README.md) describes the planned
shared Rust engine for Afar, starting with iOS and macOS. The
[build order](docs/design/README.md#what-order-to-build-this-in) pairs each
library increment with a working app feature or a new connection.

## Build for macOS

The standalone Mac project targets macOS 14 and later. With Xcode, XcodeGen
and stable Rust installed, run this from the repository root to build and open Afar.

```sh
make macos
```

To work in Xcode, generate and open the project.

```sh
xcodegen generate --spec project-macos.yml
open AfarMac.xcodeproj
```

Run the **AfarMac** scheme on **My Mac**. Debug builds use the active
architecture. For a universal release, install both Rust targets with
`rustup target add aarch64-apple-darwin x86_64-apple-darwin`. The Mac project
has no Swift package dependencies. Its Swift-to-Rust bridge lives in
[Apple/Shared](Apple/Shared), with the platform UI in [Mac](Mac).

## Build for iPhone and iPad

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

To exercise the saved-computer lifecycle with two synthetic servers, run
`SIMULATOR_UDID=<disposable-simulator> e2e/test-saved-computers.sh` on a simulator
with an empty Afar library. The Apple fixture uses Python cryptography, OpenSSL 3
and FFmpeg with libx265. Set `PYTHON` and `OPENSSL` to select those executables.
The test checks matching, changed and missing keys and attaches four screenshots.

### macOS UI tests

The Mac app can connect to the local test desktop at `127.0.0.1:5901`. Run the Mac UI suite against
the fixture to exercise login, rendering, typing, dragging, right-clicking,
scrolling and disconnect. To include the host-key and background-resume test,
start a fresh `e2e/apple_media_fixture.py --saved-computers-test --port 15944`
and set `TEST_RUNNER_AFAR_SAVED_MEDIA_PORT=15944` when running the suite.

```sh
docker compose -f e2e/compose.yml up -d --build --wait
. e2e/test.env
TEST_RUNNER_VNC_E2E_PORT=5901 \
TEST_RUNNER_VNC_E2E_PASSWORD="$VNC_PASSWORD" \
  xcodebuild test -project AfarMac.xcodeproj -scheme AfarMac \
    -destination 'platform=macOS' -parallel-testing-enabled NO
```

### Local interactive desktop

Run `docker compose -f e2e/compose.yml up -d --build --wait`. Open
`127.0.0.1:5901` in the iOS simulator or a Debug Mac build and choose **Connect**. Enter the fixture’s
`VNC_PASSWORD` from `e2e/test.env`. Rust connects directly to x11vnc with RFB
3.8 security type 2. Classic VNC accepts up to eight password bytes. The
fixture publishes only on loopback. Use `docker compose -f e2e/compose.yml down`
to stop the desktop.

With the container running, this Rust test logs in directly and checks the
desktop dimensions and pixels. It only needs the VNC fixture password.

```sh
. e2e/test.env
VNC_PASSWORD="$VNC_PASSWORD" cargo test --locked --manifest-path rust/afar/Cargo.toml \
  watch::fixture_tests::local_x11_desktop -- --exact --ignored
```

The separate Apple account fixtures on ports 5902 and 5904 exercise type 30
login, incremental frames, and display-stall recovery. The Rust suite also
opens the Linux and simulated Apple desktops concurrently and checks that the
Apple session continues to receive updates after the Linux session closes.

To try the simulator acceptance scenario manually, type `afar-input-check` in
the remote terminal. Click the masked field, type the sample shown on screen,
and press Return. Drag, right-click, and scroll as prompted. Escape closes the
check and returns to the terminal. The UI test samples the resulting desktop colors. On iPhone it uses trackpad
gestures. On iPad it also exercises XCTest’s mouse and wheel events. The fixture uses an X11 window in
place of the macOS lock screen.
