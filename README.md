# Afar

Afar is a native screen sharing client for Mac, iPhone and iPad. The Mac app
uses the [Afar Rust library](rust/afar/src/lib.rs) for endpoint parsing, login,
display updates and input. On iOS the Control Desktop and Watch Desktop actions
use the same library. The iOS Connect action uses RoyalVNCKit for other VNC servers.

## Use Afar on macOS

Enable Screen Sharing on the remote Mac and connect both Macs to Tailscale.
Enter the remote Mac’s MagicDNS name or tailnet IP, choose **Control** or
**View only**, and click **Connect**. Compare the displayed peer address with
the remote Mac’s address in Tailscale before entering its account credentials.
Afar remembers the last address and asks for the password at each login.

In Control mode, click inside the desktop to focus it. Use the mouse, trackpad
and keyboard directly. Command-W closes the local window and Command-Q quits
Afar. Closing the window or choosing **Disconnect** ends the session.

## Use Afar on iPhone and iPad

Tap a link such as `vnc://mini.local:5901` to review the host in Afar, then tap
**Connect**. During a session, canceling the review returns to your desktop.
You can also enter the address directly. The default port is 5900. Enter
credentials in the login fields. Links with credentials, paths, queries or
fragments are rejected (a single trailing slash is accepted).

## Watch a Mac on your tailnet

Enable Screen Sharing on the Mac and connect both devices to Tailscale. Enter the
Mac’s MagicDNS name or tailnet IP in Afar and tap **Control Desktop**. At **Confirm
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
observed on the mini. Type 30 encrypts the login credentials. Tailscale protects screen traffic and keyboard and pointer events. The user confirms the VPN and peer identity. Rust prefers zlib-compressed updates and accepts Raw
32-bit pixels, applies incremental rectangles and supports desktop size changes
up to 8,847,360 pixels. Unsupported configurations surface a connection error.

## Apple High Performance preview

On iPhone or iPad, choose **High Performance Mac**. On macOS, select **High
Performance virtual display** before connecting. Verify the numeric Tailscale
peer and SHA-256 host key, then sign in with a Mac account. This requests one
1280 × 720 SDR virtual display at up to 60 Hz. The host chooses the display
it grants. Apple's virtual-display session can blank the physical display.

Afar owns RSA-SRP, protected control, virtual-display requests, SRTP and HEVC
packet assembly in Rust. The Apple viewer passes the compressed video to
VideoToolbox. On Linux, enable the `linux-ffmpeg` Cargo feature for the
libavcodec software decoder. A Rust application can also consume the compressed
video directly. The first profile delivers video and input. Audio playback is
a later increment.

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

Afar displayed the real Mini's locked console in the iOS simulator at
1280 × 720. The Mini reported about 30 transmitted frames per second during
the check, and its pointer moved with the viewer's swipes. The native ARM64
Linux example also authenticated to the Mini and decoded live video through
libavcodec. For Docker Desktop validation, a local relay carried the encrypted
traffic across the container's port-translating NAT. A native Linux viewer
needs a return path to its fixed UDP media port. Use `--move-pointer` on the
headless example to exercise input without clicking or typing.

The physical iPhone Duo also displayed the locked Mini at 1280 × 720 and
controlled its pointer. This check used the phone as the sole High Performance
viewer. The locked-to-unlocked transition still needs a live check. The Mac
app, simulator and Linux viewer also have synthetic video and input coverage
for development.

## Design

The [remote-desktop library design](docs/design/README.md) describes the planned
shared Rust engine for Afar, starting with iOS and macOS. The
[build order](docs/design/README.md#what-order-to-build-this-in) pairs each
library increment with a working app feature or a new connection.

## Build for macOS

The standalone Mac project targets macOS 14 and later. With Xcode, XcodeGen
and stable Rust installed, generate and open the project from the repository root.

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

### macOS UI tests

A Debug build can also connect to the local test desktop at `127.0.0.1:5901`.
Release builds require the confirmed tailnet route. Run the Mac UI suite against
the fixture to exercise login, rendering, typing, dragging, right-clicking,
scrolling and disconnect.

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
`127.0.0.1:5901` in the iOS simulator or a Debug Mac build and choose control
or view-only access. At **Confirm VNC desktop**, enter the fixture’s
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
