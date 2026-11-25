# What each client provides

Afar supplies consistent protocol behavior and facts. Each client chooses how to present and interact with them. These are integration responsibilities, not prescribed screens or a shared UI framework.

Deliver the first live session on iOS/iPadOS and macOS. For each later port, bring up the same supported host profile through a native app and validate its device-specific behavior. Apply the responsibilities below as features reach that client. [Product build order](README.md#what-order-to-build-this-in)

## Common responsibilities

| Client supplies | Afar supplies |
| --- | --- |
| Connection picker, saved profiles and explicit user intent | Validated connection configuration and endpoint parsing |
| Native credential/trust prompts and secure storage | Required fields, challenge identity/expiry, peer evidence and policy enforcement |
| Windows, tabs, view hierarchy, GPU/software rendering and frame scheduling | Coherent pixel surfaces, damage, cursor, topology and buffer lifetime contract |
| Native keyboard, IME, pointer and gesture handling | Protocol mappings, key/button tracking, coordinate validation and input capability checks |
| Choice of local versus remote shortcuts, touch mode, zoom and pan | Optional shared mapping helpers and remote layout metadata |
| OS clipboard access and user-facing sharing choices | Format negotiation, direction permissions, bounded transfer and loop prevention |
| Foreground/background, sleep/wake, focus, network-path and memory-pressure notifications | Deterministic suspension/reconnect transitions and bounded resource use |
| Localized messages, status presentation, accessibility and support-report UI | Stable error codes, safe parameters, retry state and redacted diagnostics |
| Profile and trust persistence, migrations, account sync if desired | Serializable nonsecret configuration and versioned contracts |
| Installation, signing, packaging, OS permissions and app updates | Platform build artifacts, API/ABI versions and supported-feature metadata |
| Clipboard/password acquisition, dictation recognition, paste permission and remote-layout selection | Shared Unicode/layout text planner, pacing, secret propagation and partial-delivery results |
| URL-scheme registration, fast-launch UI and warning presentation | `vnc://` parsing, address classification, trust facts and first-frame/latency measurements |

The first major extension is Apple Screen Sharing, designed for clients on every target OS. Each client additionally provides exact local video/audio decoder capabilities, timed-frame rendering, audio output/interruption hooks, and display-size preferences. Afar owns Apple authentication, record protection, UDP media handling, remote display negotiation and recovery. [Apple Screen Sharing design](APPLE.md)

Clients submit finalized dictated segments, not interim transcripts, and use the secret-typing path for saved passwords. They choose layout/strategy overrides and explicit paste fallback without implementing their own key loops. Clients also acknowledge first rendered presentation for accurate check-in timing and display remote lock state without assuming the local physical LEDs match it. See [TEXT_INPUT.md](TEXT_INPUT.md) and [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md).

Every client must provide a way to cancel connection attempts and disconnect an active session. It must distinguish a live desktop from a stale last frame, present an actionable terminal error, and explain when a requested capability is unavailable. It chooses the visual treatment and wording.

A useful minimal client needs connection entry, a display view, input handling, connection status, credential/trust interaction, disconnect/cancel, and readable errors. Discovery, account login, tabs and saved favorites are optional product features.

## Error messages and details

Place the error where the person can act on it. For rejected credentials, return to sign-in for the selected computer, retain the username, and clear the password field. Show what happened and, when possible, what the person can do next. Give each message a **Details** action that opens a readable report with **Copy details**. The report should identify the operation, failing condition and searchable code, together with the time and app build. Keep credentials and private payloads out of the report.

On Apple platforms, create an `AfarErrorReport` at the failure site and present it with `ErrorNotice(report:)`. Rust failure sites can use `ErrorReport::error` to pass the message and diagnostic through the connection status API as separate fields. [Shared Apple components](../../Apple/Shared/ErrorNotice.swift) · [Rust error report](../../rust/afar/src/error_report.rs)

## Windows

- Choose the native application stack independently; consume Rust directly or through a tested binding/ABI.
- Map native physical keys, text composition, AltGr, lock keys and shortcuts without conflating physical position with the resulting character. Test keyboard layout changes during a session.
- Handle per-monitor DPI, desktop scaling, pointer capture, focus changes and monitor movement; use shared transform helpers where helpful.
- Integrate an OS credential vault or another explicit secure provider, and the intended enterprise/private certificate trust sources. A Rust TLS stack does not automatically reproduce every Windows trust-policy behavior.
- Package the supported architecture artifacts, provisionally x86-64 and ARM64, and expose build features for diagnostics.
- As a viewer, sending input over the remote protocol is different from injecting input into the local operating system. Do not add host capture or elevated-service permissions merely to implement a viewer.

## macOS

- Use Swift/AppKit/SwiftUI or another chosen frontend; marshal events to the application's UI executor.
- Integrate secure credential storage, trust preferences and local-network permission behavior. Local-network privacy also applies to modern macOS. [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).
- Handle Retina scaling, multiple displays, Command/Option/Control mapping, dead keys, IME, scroll gestures and focus loss.
- Test sleep/wake, network transitions, window occlusion and renderer replacement without losing session lifecycle events.
- For sandboxed distributions, configure the required outbound networking and other applicable entitlements. Do not request screen capture or accessibility privileges unless the application actually performs a feature requiring them.
- Distinguish running the Afar viewer on macOS from connecting to a Mac host. The latter needs a separately tested server/authentication profile.
- For the Apple extension, supply native codec providers where appropriate and report exact supported HEVC/AAC profiles. Keep protocol negotiation independent of Apple-only frameworks so other operating systems can connect to the same Mac host.

## iOS and iPadOS

- Provide a native Swift-facing integration and signed device/simulator artifacts. Test the actual supported Swift concurrency mode and FFI cancellation behavior.
- Own touch interaction: direct touch versus trackpad emulation, dragging, zoom/pan, on-screen modifiers, software keyboard and hardware keyboard behavior. A desktop framebuffer is not automatically a touch-native remote interface.
- Translate rotation, safe areas and keyboard occlusion into local presentation changes. Request remote resize only when supported and desired; rotating the phone need not resize the remote computer.
- Configure local-network usage descriptions and discovery declarations when applicable. Initiate permission-sensitive interaction in an appropriate foreground context. A permission failure should not become a misleading “wrong password” or endless retry. [Apple local-network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).
- Signal foreground/background, lock, network changes, thermal pressure and memory warnings. Do not promise that an interactive socket stays alive while the application is suspended. Resume by validating or rebuilding the connection according to policy. [Apple networking lifecycle](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/NetworkingOverview/Platform-SpecificNetworkingTechnologies/Platform-SpecificNetworkingTechnologies.html).
- Manage application-switcher snapshots and retained remote screenshots according to user privacy preferences. Release large surfaces when background memory policy requires it.
- Make pasteboard reads/writes intentional and compatible with platform permission behavior; do not continuously inspect the clipboard.
- Preserve a visible cancellation path during authentication and retries. Dismissing a view must cancel its challenges and release subscriptions safely.
- For the phone-shaped Mac desktop, express desired logical size and backing scale separately, use the host-confirmed geometry for input mapping, and decide when rotation or keyboard appearance merits a remote resize. Show an unsupported portrait mode honestly instead of presenting a local crop as a newly created Mac display.
- Handle audio-session interruption and unavailable decoder profiles independently from the control connection. Do not assume every iPhone/iPad hardware decoder accepts the exact HEVC 4:4:4 profile offered by the peer.

## Android

Start with a native connection form and a live surface backed by the shared Rust session. The app owns touch and IME input, credential storage, and activity/surface lifecycle. Verify that recreating the view detaches the old renderer and that canceling a connection releases its callbacks on a device.

## visionOS

- Include visionOS as a client target. The Rust documentation currently lists `aarch64-apple-visionos` and `aarch64-apple-visionos-sim` as **Tier 2 without host tools**, distributed through rustup and cross-compiled with the visionOS SDK. This is not Tier 1 runtime coverage or proof that Afar's dependencies work. [Rust visionOS target documentation](https://doc.rust-lang.org/rustc/platform-support/apple-visionos.html).
- Provide a native Swift-facing client, UI-executor delivery, window/scene lifecycle, keyboard/text entry and deliberate spatial pointer/gesture mapping. Keep the remote desktop's coordinate system separate from local spatial presentation.
- Share applicable Apple credential/network/privacy integration, but validate visionOS permissions and SDK behavior directly rather than assuming every iOS path is interchangeable.
- Check crypto, FFI and exact codec profiles on device and simulator. Handle scene inactivity, audio interruptions, resource limits and suspension through the common lifecycle contract. Report first presentation from the actual client renderer.

## Linux desktops

- Choose GTK, Qt, another native frontend, or a direct Rust UI without changing the engine.
- Integrate X11 or Wayland keyboard/input, clipboard and display scaling through the chosen toolkit/platform layer. Wayland does not mean a different VNC wire implementation.
- Select a secret-store provider and handle systems without an unlocked graphical keyring. Never silently fall back to plaintext credential files.
- Test the intended desktop environments, window systems, fractional scaling, multi-monitor arrangements and sandbox packaging.
- Keep session handling independent of a running desktop bus where possible so a headless harness or kiosk can use the library with explicit providers.

## Raspberry Pi and other constrained Linux clients

- Begin with an explicitly named hardware/OS baseline, provisionally Pi 4 or Pi 5 with 64-bit Linux. This is a proposed testing baseline, not exclusion of other hardware.
- Treat ARMv7/32-bit support as a separate tested target if desired; compiler support does not prove all crypto/codec dependencies work or fit memory.
- Supply lower resource limits, conservative update cadence and a software-rendering fallback. Expose an understandable “desktop too large” error instead of exhausting memory.
- Measure sustained decode/render performance and thermals on hardware, including a slow network and large desktop. A successful cross-build or emulated test is insufficient.
- Viewer support is separate from Pi server support. Validate remote Pi configurations against their actual server, security settings and desktop stack. [Raspberry Pi remote access](https://www.raspberrypi.com/documentation/computers/remote-access.html).

The [Rust target list](https://doc.rust-lang.org/stable/rustc/platform-support.html) confirms target availability and toolchain support tiers. Afar's release matrix must additionally prove its own dependency builds and runtime behavior.

## Presentation and accessibility contract

Clients should make connection state, retry progress, secure/legacy status, input ownership, view-only mode and unavailable features perceivable through their platform's accessibility APIs. Expose keyboard navigation and a reliable way to release remote shortcut capture.

Framebuffer pixels do not provide a remote accessibility tree. An accessible local shell is feasible; promising screen-reader access to arbitrary remote applications requires a separately supported semantic channel or an explicitly designed assistive feature. Document that limit honestly.

Use protocol facts to generate native messaging. For example: a host identity change deserves a trust decision; an unsupported encoding deserves compatibility information; a timeout deserves endpoint/network troubleshooting. These should not all appear as “connection failed.”

## Client acceptance checklist

- Cancel during DNS, TLS, credential prompts and retry delay.
- Close the view with in-flight frames, callbacks and operations without leaks or callbacks into destroyed UI.
- Demonstrate correct keyboard behavior for at least two materially different layouts and an IME.
- Demonstrate focus-loss release behavior, view-only enforcement and stale-frame input gating.
- Demonstrate disconnect/reconnect without replayed input or unsolicited clipboard transmission.
- Demonstrate accurate trust, permission and unsupported-feature messaging.
- Demonstrate Unicode/layout typing, modifier conflicts, partial cancellation, explicit paste fallback and secret redaction; unknown Unicode support must not trigger silent character substitution.
- Demonstrate URI launch without credential leakage, accurate selected-peer address facts and stale/unknown latency presentation.
- Demonstrate the optional demo without networking, real credentials or writes to the system clipboard.
- Demonstrate smooth behavior when rendering is slower than incoming updates.
- For Apple-capable builds, demonstrate requested versus actual virtual-display geometry, media-path failure without misleading authentication errors, exact codec capability reporting, and explicit horizontal-scroll availability.
- Export a useful support report containing no credentials, screen pixels, clipboard text or typed input.
