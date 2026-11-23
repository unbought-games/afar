# Prior art and implementation ownership

Research date: November 22, 2026. This review used primary project documentation, selected source files, protocol specifications and platform documentation. No candidates were built, benchmarked, penetration-tested, or exercised against servers. A documented feature is not a verified Afar capability.

Follow-up research and contracts are recorded in [TEXT_INPUT.md](TEXT_INPUT.md) and [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md): XKB Unicode mappings, VeNCrypt Plain/X.509/anonymous-TLS distinctions, pinned PiKVM/Pi OS source defaults, URI handling, address classification and health measurements. [CLIENTS.md](CLIENTS.md) records visionOS's verified Rust Tier 2 status; [VALIDATION.md](VALIDATION.md) adds every macOS beta, LED/text tests and the shared demo harness.

## Main findings

**Afar should own its remote-desktop implementation.** Existing projects show useful separations and interoperability lessons. None should become a mandatory whole-engine dependency that dictates Afar's API, runtime behavior or compatibility policy.

“Borrow” means adapt selected, understood, license-compatible work with attribution and tests. Editing borrowed code does not remove its license obligations. Prefer specifications and original implementations for Afar's core structure; retain provenance for any adapted algorithms or code. Lower-level dependencies remain desirable and explicitly approved by the owner.

| Prior art | Evidence and useful lesson | Afar decision |
| --- | --- | --- |
| **vnc-rs** | Rust event-oriented VNC engine separates frontend rendering from protocol activity. README documents Tight/ZRLE/Raw, limits and negotiated resizing. MIT/Apache-2.0. [README](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/README.md) | Closest small Rust reference. Study framing, decoder structure and interoperability; adapt selected parts only after review. Do not inherit its whole session engine. |
| **whitequark/rust-vnc** | Rust protocol/client state machine, SDL client and proxy; documented QEMU/Xen workarounds. README states MIT/Apache-2.0. [Repository](https://github.com/whitequark/rust-vnc) | Historical reference for keyboard and server quirks. Do not treat its completeness claims or examples as current security assurance. |
| **IronRDP** | Modular Rust RDP with I/O-free foundational crates, state machines and explicit architectural invariants. MIT/Apache-2.0. [Architecture](https://github.com/Devolutions/IronRDP/blob/79e763a04dc9b22962559d33bdce074d08cf4c84/ARCHITECTURE.md), [project](https://github.com/Devolutions/IronRDP) | Strong architecture reference and future interoperability comparator. Any future RDP engine remains Afar-owned. |
| **noVNC** | Separate credential, verification, security-failure and capability events; its public object also owns browser presentation. Core is MPL-2.0. [API](https://github.com/novnc/noVNC/blob/e8b5024d4603587b29ffede4fbd28b1fa2939829/docs/API.md), [license](https://github.com/novnc/noVNC/blob/master/LICENSE.txt) | Learn challenge/event and real-server compatibility patterns. Afar should expose comparable facts without DOM/UI ownership. Prefer behavioral reference over source adaptation. |
| **TigerVNC / rfbproto** | TigerVNC points implementers to a community specification covering extensions beyond the RFC. [TigerVNC](https://tigervnc.org/), [extension specification](https://github.com/rfbproto/rfbproto/blob/3e750973cfce804d2885e6c44127dc5727f1a211/rfbproto.rst) | Protocol reference and server/viewer interoperability target; not a single definitive promise that every implementation behaves identically. |
| **LibVNCClient / LibVNCServer** | C libraries documenting numerous security modes and encodings; GPL-2.0-or-later. [README](https://github.com/LibVNC/libvncserver/blob/master/README.md) | Compatibility reference and test peer. Do not make a C wrapper the owned Rust engine or copy implementation into a differently licensed library without resolving licensing. |
| **FreeRDP** | Apache-licensed RDP implementation with platform builds and protocol references. [Project](https://github.com/FreeRDP/FreeRDP/blob/master/README.md) | Mature comparison target for future RDP scenarios, not Afar's production backend. |
| **RustDesk** | Rust remote-desktop application with rendezvous/relay concepts and native dependencies; AGPL-3.0 license text. [README](https://github.com/rustdesk/rustdesk/blob/master/README.md), [license](https://github.com/rustdesk/rustdesk/blob/master/LICENCE) | Reference for the breadth of a complete remote-access product. Its application/relay architecture is not the requested library boundary. No implied VNC compatibility or source reuse decision. |
| **Apache Guacamole** | Common protocol abstractions plus protocol-specific client plugins and a gateway architecture. [Architecture](https://guacamole.apache.org/doc/gug/guacamole-architecture.html) | Useful precedent for shared contracts and per-protocol adapters. Afar does not require a gateway, browser frontend or new intermediate wire protocol. |

## Specific findings from vnc-rs source

Reviewed default-branch revision `74c388745b9ca22099277480c3c6f34522b2f1d4`. This is distinct from a published crate release; docs.rs and repository HEAD must not be assumed identical.

- The connector has a special Apple ARD credential path and legacy fallback behavior. In its ordinary path, it checks for `None` before VNC password authentication. Afar needs an explicit policy-selected mechanism and no silent security downgrade. [Connector](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/src/client/connector.rs).
- The security enumeration recognizes TLS and VeNCrypt identifiers, but that is not evidence of completed implementations: the inspected connector rejects other ordinary methods beyond VNC authentication. Afar's compatibility matrix must reflect executable paths, not enum names. [Authentication definitions](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/src/client/auth.rs), [connector](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/src/client/connector.rs).
- Errors include useful typed cases, but also generic strings and a generic channel-closed conversion. Afar needs stage, operation, retry, security and causal context above that level. [Errors](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/src/error.rs).
- The README's decoder limits and resize behavior are valuable evidence of operational concerns. Per-message limits still need a total-session budget, and renderer-independent events still need a precise pixel ownership/backpressure contract. [README](https://github.com/HsuJv/vnc-rs/blob/74c388745b9ca22099277480c3c6f34522b2f1d4/README.md).

These are targeted design observations, not an exhaustive security audit or a claim that the project is unusable.

## Lower-level dependency boundary

| Facility | Proposed approach | Afar retains ownership of |
| --- | --- | --- |
| Runtime/networking | Evaluate Tokio as the standard driver; retain externally driven core | Session scheduling semantics, cancellation, timeouts and retries |
| TLS | Prefer rustls with an explicitly chosen supported crypto provider and trust integration | When protection is negotiated, endpoint identity, accepted mechanisms and policy |
| Cryptographic primitives | Maintained implementations for legacy DES and any required modern primitives; OS-backed secure randomness | Protocol-specific challenge formats and safe method selection; no custom cryptographic primitives |
| Compression/images | Audited, maintained zlib and JPEG libraries; prefer suitable Rust implementations where practical | RFB Tight/ZRLE framing, compression-stream lifecycle, size/work limits and pixel correctness |
| Buffers/errors/observability | Evaluate established byte-buffer, typed-error, tracing and secret-zeroization utilities | Public records, redaction rules and resource budgets |
| Language bindings | Evaluate UniFFI for control-plane bindings; C ABI where appropriate | Stable data contracts, ownership, cancellation and high-volume frame access |

Only rustls and UniFFI were reviewed here as concrete supporting-library documentation; the remaining entries are facility choices, not completed dependency selections. Before implementation, verify each exact crate/version, maintenance, license, native build requirements, vulnerabilities and target coverage.

[Rustls](https://docs.rs/rustls/latest/rustls/) separates TLS from I/O, supports modern TLS, and allows crypto-provider selection. Its default crypto provider can bring non-Rust build dependencies. “Written in Rust” should mean Afar's owned logic is Rust; it should not accidentally promise a dependency tree with no C or assembly. Select providers explicitly and test cross-compilation.

[UniFFI](https://mozilla.github.io/uniffi-rs/next/swift/overview.html) supplies Swift bindings, but its documentation flags Swift 6 concurrency limitations. Verify the selected release and application's concurrency mode before committing to it. This matters independently of whether a simple Swift call compiles.

Do not adopt a lower-level library merely because it is pure Rust. Evaluate correctness, maintenance, security posture, interoperability and packaging. Wrap dependencies at meaningful seams; avoid inventing a general abstraction over every utility crate.

## Research implications

### Apple extension research update

Apple compatibility is now the first major extension; RDP remains an eventual target. [APPLE.md](APPLE.md) records the evidence and design implications in detail.

- [Apple's screen-sharing options](https://support.apple.com/en-tm/guide/mac-help/mchl1883115d/mac) and [connection guide](https://support.apple.com/en-au/guide/mac-help/-mh14066/mac) document High Performance and virtual displays. They do not specify the third-party wire protocol or guarantee arbitrary portrait resolutions.
- [iShareScreen](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/README.md), revision `9ab40d3a3151524f954cff9d6239d891197c1705`, supplies a working-client reference and an [experimental protocol document](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md). The README declares AGPL-3.0-or-later. Use it as behavioral research, not an automatically approved source-code dependency.
- The document distinguishes captured type-33 authentication from type-36 capture gaps, Apple control-record encryption from SRTP media, and framebuffer encoding 1011 from HEVC. Its unresolved codec and repeated-rekey details must become Afar research/test gates.
- The [input source](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/src/isharescreen/proxy/input.py) uses Apple's encrypted pointer wrapper but discards horizontal scroll. This does not confirm the claim that encrypted input enables horizontal scroll; that remains a targeted interoperability hypothesis.
- [LibVNCServer issue 696](https://github.com/LibVNC/libvncserver/issues/696) and [PR 698](https://github.com/LibVNC/libvncserver/pull/698) supply additional research leads. PR 698 was open/unmerged when checked, with head `b16271e95d53aae7a93c3d5bc9b86f6072ab3a56`. Do not mistake proposed support for a shipped feature.

The lower-level dependency evaluation must now include SRTP/SRTCP, exact HEVC/AAC profiles, native codec bindings, packet buffering and media timing. Do not build cryptographic primitives or general video/audio decoders merely to own the Apple protocol. Nor should generic codec availability imply support for Apple's exact profiles, packetization or display/media renegotiation.

### General implications

- Protocol support, authentication support and safe default policy are separate claims.
- A VNC connection to macOS does not imply parity with Apple's complete Screen Sharing/Remote Desktop feature set. Apple documents a specific VNC-viewer configuration. [Apple guide](https://support.apple.com/en-au/guide/remote-desktop/apde0dd523e/mac).
- A Raspberry Pi target includes both CPU/build concerns and server/desktop-stack differences. Test the selected Pi OS/server setup rather than treating “Pi” as a protocol. [Pi remote-access documentation](https://www.raspberrypi.com/documentation/computers/remote-access.html).
- RDP's reconnection mechanism is protocol-specific and requires secret state. It cannot justify an API promise of universal session resumption. [Microsoft automatic reconnection](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/e729948a-3f4e-4568-9aef-d355e30b5389).
- OS lifecycle and permission requirements remain application responsibilities even when protocol logic is shared. [Apple local-network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy), [Apple networking lifecycle](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/NetworkingOverview/Platform-SpecificNetworkingTechnologies/Platform-SpecificNetworkingTechnologies.html).

Before adapting source, record its upstream URL, immutable revision, original license/notices, adapted behavior and tests. Choose Afar's license deliberately; MIT OR Apache-2.0 is a proposal for broad library use, not an adopted license. Do not infer that changing code or putting it in another file makes licenses interchangeable.
