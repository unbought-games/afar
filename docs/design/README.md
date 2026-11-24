# Afar remote-desktop library design

Afar will use one owned, portable Rust remote-desktop library. The first clients are the existing iPhone/iPad app and a native Mac viewer. The same library should serve other practical targets, including Windows, Linux/Raspberry Pi, Android and visionOS, as Afar brings a working client to each.

Rust implements endpoint parsing and view-only and interactive RFB sessions over an explicitly confirmed tailnet route. The [Mac app](../../Mac) uses the shared Swift-to-Rust bridge for every session. The [mobile app](../../README.md) targets iPhone and iPad on iOS 17 or later and uses SwiftUI, UIKit, and RoyalVNCKit, pinned at `090b96e` in [project.yml](../../project.yml).

## Current app baseline

| Area | Current implementation |
| --- | --- |
| Connection | The connect form and iOS link handler share the Rust endpoint parser. Opening a link presents the destination for review. The detailed URI design also covers later options. [Endpoint.swift](../../Apple/Shared/Endpoint.swift), [connection design](CONNECTION_DETAILS.md#endpoint-parsing-for-fast-launch) |
| Session and credentials | Rust handles Control Desktop and Watch Desktop, including Apple account (type 30) and classic VNC password (type 2) login, zlib or Raw screen updates and interactive RFB input. Connect uses RoyalVNCKit. The app stores successful login passwords in Keychain. The opt-in High Performance preview uses RSA-SRP, a virtual display and protected HEVC video. The standard Rust paths continue to use types 30 and 2. [Preview and validation status](../../README.md#apple-high-performance-preview). [VNCSession.swift](../../App/VNCSession.swift), [SavedPassword.swift](../../App/SavedPassword.swift), [Apple design](APPLE.md) |
| Input and display | The app provides local zoom, trackpad gestures with two-axis wheel events, and ASCII-oriented software keyboard input. The proposed library adds shared Unicode and secret typing. [RemoteScreenView.swift](../../App/RemoteScreenView.swift), [text input design](TEXT_INPUT.md) |
| Test coverage | The Swift app has fixtures for x11vnc and simulated Apple Remote Desktop type 30 login, plus UI tests for opening a link and reviewing the destination. The Rust tests exercise login, cancellation, incremental pixels and input ordering. The simulator drives an X11 desktop directly through x11vnc. [EndToEndTests.swift](../../Tests/EndToEndTests.swift), [validation plan](VALIDATION.md) |

## Architecture

Build one public library with independently testable internal modules. Afar owns protocol negotiation, authentication orchestration, codecs for remote-desktop messages, connection lifecycle, recovery, capability reporting, and errors. Use established lower-level libraries for networking, TLS, cryptographic primitives, compression, image decoding, and bindings.

Each application owns its presentation, gestures, window management, operating-system integration, and persistent settings. A Swift iPad app and a Windows desktop app should share the same connection behavior without sharing a prescribed interface.

Start with VNC interoperability. **Apple Screen Sharing compatibility is the first major extension**, including modern Apple login, protected control/input, Apple encodings, virtual displays and High Performance media. The leading product case is a Mac desktop whose remote display fits a phone, rather than merely shrinking an existing monitor. **RDP remains an eventual supported protocol**, after the Apple expansion. Validate the architecture against both before stabilizing the API. Hosting is a separate possible extension, not a first-release requirement.

## What order to build this in

Every Rust feature ships with an Afar experience that calls it. Start each increment by naming what someone can now do, on which client, against which host. Implement the smallest shared behavior that makes that work, put it in a build someone can try, and use their experience to choose the next increment. A newly reachable host, a safer login or a shorter wait for live pixels can all be delivered through an existing screen.

| Order | What someone can try in Afar | Smallest Rust increment and proof |
| --- | --- | --- |
| 1 | Tap a `vnc://` link on iPhone, review the destination in the existing Connect form, and open the session. | Bind a Rust endpoint parser to Swift. Start with host and optional port, preserve existing typed addresses, and reject credentials or unsupported link options before saving or logging the address. The app owns URL registration and user confirmation. Connect to the existing x11vnc fixture through RoyalVNCKit and try a rejected link. |
| 2 | Choose a view-only connection and watch a real desktop change on iPhone. Cancel, disconnect, or see why login failed. | The selected profile is macOS Screen Sharing on the mini over Tailscale. Rust negotiates RFB 3.8 and type 30, exposes the actual peer for confirmation, and renders bounded Raw rectangles. Verify a visible remote change on device. [Watch Desktop](../../README.md#watch-a-mac-on-your-tailnet) |
| 3 | Control the Mac from the phone. | Reuse the trackpad and keyboard UI. Rust serializes pointer, button, wheel and key events independently of frame consumption. Exercise the full interaction through the simulator and local X11 desktop. |
| 4 | Open and control the same desktop in an Afar window on a Mac. | Reuse the Rust session, input, and Swift binding. Add native mouse and keyboard capture, then verify live updates and closing the window mid-connection. |
| 5 | Open a Mac through Apple Screen Sharing, then try a Mac desktop sized for the phone. | Take one host/login profile through to a usable desktop. Once it works, try one portrait mode on eligible hardware and show the geometry the host granted. The [Apple increments](APPLE.md#delivery-within-the-apple-expansion) cover dependencies and evidence for each subsequent unlock. |

**Migrate a connection at a time.** Keep the existing RoyalVNCKit control path available, including legacy Mac login, while Rust targets the confirmed tailnet profile. Select the session backend before connecting. Trust or login failure ends that attempt. Move an existing profile to Rust by default once the same host, login, display and controls work through the app. Retire the old path when its remaining profiles have crossed over.

**Choose the next increment from use.** If a check-in is slow, measure time to the first frame presented on the phone, then try one encoding against that same host. If a user cannot type their name, add the text strategy that enters it in their remote field. If returning from the background leaves the screen stale, deliver a fresh frame on resume. Each increment includes the relevant failure case and a repeatable check from the [validation catalogue](VALIDATION.md). Reorder the backlog as those results come in.

**Expand through a client or a connection.** A Windows, Linux, Android or visionOS port starts by opening one supported desktop from that device through the same Rust session. Add bindings and OS adapters as the client needs them. After the Apple expansion, start RDP with one authenticated Windows session visible in an existing Afar client. Hosting remains a separate product decision.

## Terminology and scope

- **Client/viewer:** the app on the device you are using to connect from.
- **Host/server:** the computer and software you connect to and control.
- **VNC:** a family of remote-desktop implementations using the Remote Framebuffer protocol, abbreviated RFB. [Protocol definition](https://www.rfc-editor.org/rfc/rfc6143.html).
- **RDP:** Microsoft's Remote Desktop Protocol. Supporting it would let Afar connect to compatible Windows Remote Desktop services and other RDP servers. It is a different protocol, not a newer version of VNC. [Microsoft specification](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/).
- **Apple Screen Sharing extensions:** Apple's additions around RFB, including login, encrypted control, display configuration and a separate media path. Supporting a Mac through these extensions is distinct from connecting through RDP.
- **Transport:** how protocol bytes travel, such as a TCP connection or an authenticated tunnel.

The platform list describes where Afar clients run. It does not imply that each operating system exposes a compatible server by default, or that hosting is possible with identical capabilities everywhere.

The owner confirmed implementation ownership, selective open-source adaptation, established lower-level dependencies, Apple compatibility as the first major extension, and eventual RDP support. Host support, minimum OS versions, and the project's license remain proposed decisions. Exact Apple feature availability depends on interoperability evidence; the roadmap is not a claim of implemented support.

## Read the design

| Document | Contents |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Architecture, contracts, protocol quirks, authentication, security, frames, input, errors, and reconnect behavior |
| [APPLE.md](APPLE.md) | First major extension: Apple authentication, record layer, encodings, UDP media, phone-shaped virtual displays and input |
| [TEXT_INPUT.md](TEXT_INPUT.md) | Unicode/layout text typing, paced modifiers, per-server evidence, explicit paste fallback and secret handling |
| [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md) | VeNCrypt/Pi compatibility findings, first-frame and latency metrics, URI parsing and address classification |
| [PRIOR_ART.md](PRIOR_ART.md) | Research, evidence, ownership and reuse decisions, and source links |
| [CLIENTS.md](CLIENTS.md) | What every client provides, plus platform-specific obligations |
| [VALIDATION.md](VALIDATION.md) | Interoperability matrix, failure scenarios, resource budgets and how to verify each increment |
| [HOSTING.md](HOSTING.md) | Separate architecture and limitations if hosting is requested later |

## Longer-term design requirements

1. **A measurable compatibility promise:** exact server versions, authentication modes, encodings, and operating systems tested.
2. **Keyboard correctness:** international layouts, IME composition, modifiers, shortcuts, and focus loss need dedicated design.
3. **A bounded memory and latency contract:** especially for iOS, Raspberry Pi, multiple monitors, and slow renderers.
4. **Trust and privacy controls:** distinguish encryption from verified identity; make clipboard sharing, recording, and stored credentials explicit.
5. **Lifecycle handling:** suspend/resume, Wi-Fi changes, device sleep, and UI destruction must be normal events.
6. **Stable bindings and diagnostics:** native applications need safe buffer ownership, localizable error codes, and useful redacted support reports.
7. **Maintenance ownership:** fuzzing, dependency updates, vulnerability response, and a documented compatibility policy are part of owning the protocol implementation.
8. **Text-entry operations:** one shared typing engine for clipboard text, passwords, international characters and committed dictation, including explicit clipboard fallback.
9. **Quick check-ins and launch:** measured first-live-frame time, qualified latency estimates, `vnc://` helpers and address facts independent of trust.
10. **Platform and learning coverage:** visionOS, remote keyboard LEDs, an optional local demo, and a regression run for every macOS beta build.

Apple High Performance audio is part of the planned Apple extension, with independent availability and user controls. File transfer, printer/device redirection, remote power actions, relay infrastructure, discovery, and hosting remain separately scoped capabilities. Do not present any of these as universally available.
