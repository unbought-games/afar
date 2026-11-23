# Afar remote-desktop library design

A design for an owned Rust remote-desktop library, shared by native Windows, iOS/iPadOS, visionOS, macOS, and Linux/Raspberry Pi clients.

The Rust library is a design proposal researched on November 22, 2026. The [existing app](../../README.md) targets iPhone and iPad on iOS 17 or later and uses SwiftUI, UIKit, and RoyalVNCKit, pinned at `090b96e` in [project.yml](../../project.yml).

## Current app baseline

| Area | Current implementation |
| --- | --- |
| Connection | The connect form accepts hosts, ports, and basic `vnc://` strings. The proposed URI contract and fast-launch integration build on that parser. [Endpoint.swift](../../App/Endpoint.swift), [connection design](CONNECTION_DETAILS.md#endpoint-parsing-for-fast-launch) |
| Session and credentials | RoyalVNCKit handles VNC negotiation, including legacy Apple Remote Desktop login. The app stores successful login passwords in Keychain. Modern Apple authentication, protected input, virtual displays, and High Performance media are in the planned Apple extension. [VNCSession.swift](../../App/VNCSession.swift), [SavedPassword.swift](../../App/SavedPassword.swift), [Apple design](APPLE.md) |
| Input and display | The app provides local zoom, trackpad gestures with two-axis wheel events, and ASCII-oriented software keyboard input. The proposed library adds shared Unicode and secret typing. [RemoteScreenView.swift](../../App/RemoteScreenView.swift), [text input design](TEXT_INPUT.md) |
| Test coverage | The Swift app has fixtures for x11vnc and simulated Apple Remote Desktop type 30 login. The proposed library and real Mac compatibility have their own acceptance gates. [EndToEndTests.swift](../../Tests/EndToEndTests.swift), [validation plan](VALIDATION.md) |

Idea numbers in these documents refer to the local feature ranking in `docs/vision/README.md`.

## Recommendation

Build one public library with independently testable internal modules. Afar owns protocol negotiation, authentication orchestration, codecs for remote-desktop messages, connection lifecycle, recovery, capability reporting, and errors. Use established lower-level libraries for networking, TLS, cryptographic primitives, compression, image decoding, and bindings.

Each application owns its presentation, gestures, window management, operating-system integration, and persistent settings. A Swift iPad app and a Windows desktop app should share the same connection behavior without sharing a prescribed interface.

Start with VNC interoperability. **Apple Screen Sharing compatibility is the first major extension**, including modern Apple login, protected control/input, Apple encodings, virtual displays and High Performance media. The leading product case is a Mac desktop whose remote display fits a phone, rather than merely shrinking an existing monitor. **RDP remains an eventual supported protocol**, after the Apple expansion. Validate the architecture against both before stabilizing the API. Hosting is a separate possible extension, not a first-release requirement.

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
| [VALIDATION.md](VALIDATION.md) | Interoperability matrix, failure scenarios, resource budgets, and proposed delivery gates |
| [HOSTING.md](HOSTING.md) | Separate architecture and limitations if hosting is requested later |

## Requirements worth adding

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
