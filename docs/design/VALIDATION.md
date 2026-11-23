# Validation and proposed delivery plan

These are proposed verification gates for the owned Rust engine. The existing Swift suite gives a starting point with x11vnc and a simulated Apple Remote Desktop type 30 peer. The real-host and hardware tests below establish compatibility for the new engine. [Current app baseline](README.md#current-app-baseline)

## Build a compatibility ledger

Record exact server version, host OS, configuration, offered security methods, selected protection, encodings, extensions, client OS/architecture, dependency versions and result. “Works with VNC” is not an actionable support claim.

| Peer family | Why include it | Required scenarios |
| --- | --- | --- |
| TigerVNC | Open RFB implementation and security/extension coverage | Verified certificate-based connection; rejected certificate; negotiated encoding and resize |
| TightVNC | Common Tight encoding behavior | Tight filters, JPEG/lossless paths, compression-stream continuity, legacy auth under permitted protection |
| macOS Screen Sharing baseline | Initial RFB interoperability | Explicitly configured VNC compatibility; exact macOS/server/security settings |
| macOS Apple extension | First major expansion; see APPLE.md | Types 30/33/36 independently, record layer, Apple encodings, virtual displays, protected input and High Performance media |
| WayVNC on Pi/Linux | Wayland and constrained-host interoperability | Exact security configuration, cursor, resize/display changes and network interruption |
| PiKVM | Hardware-console input and VeNCrypt compatibility | Actual advertised 256/259/262 subtypes, X.509 trust, protected-route Plain, layout/pacing and firmware input |
| QEMU VNC | Virtual-machine consoles and historical quirks | Key mapping, CopyRect, refresh behavior, console resize and slow updates |
| LibVNCServer | Independent implementation and test harness utility | Pixel formats, clipboard bounds, clean/abrupt closure and supported auth paths |
| Selected commercial VNC server | Real deployment evidence if needed | Only documented direct-RFB configurations; proprietary cloud services remain separate |
| Windows RDP/xrdp | Eventual RDP release after Apple expansion | NLA/trust, channels, redirection, monitor layout and reconnect-cookie behavior |

These are proposed test targets, not an assertion that every listed server supports every feature. Pin and configure actual versions when tests are created.

## Protocol and security verification

1. Golden wire fixtures for each supported handshake/version/security combination, including zero-length, truncated and unexpected messages.
2. Split every message at arbitrary byte boundaries; combine messages in a single read; exercise short writes and cancellation at each external operation.
3. Fuzz parsers, Tight/ZRLE framing, pixel conversion, cursor masks, clipboard and state transitions. Assert bounded allocation/work and structured failure.
4. Differentially compare permitted protocol behavior and rendered results against independent implementations. Do not inherit another implementation's bug merely to match it.
5. Exercise CopyRect overlap, compression dictionary reuse, resize-with-updates, layout-only changes, cursor-only updates, RGB565 and byte-order differences.
6. Test unknown security offers, no acceptable method, changed trust, missing private root, expired certificate, identity mismatch and downgrade attempts. Assert that credentials are not transmitted before the selected protection policy permits it.
7. Validate secret handling across logs, errors, traces, debug formatting and language bindings. Include dependency logging in the audit.
8. Test auth rejection, lockout evidence and repeated disconnects without credential retry storms. A new route or redirected endpoint must not inherit unrelated credentials/trust automatically.

Use synthetic content in fixtures. Real session captures can contain screen data and credentials; sanitization and permission must precede inclusion. Give any adapted fixture/code its required provenance and notices.

Add specific tests for VeNCrypt Plain (256) over a verified outer route versus denial on unprotected routes; anonymous-only offers with rustls; subtype-specific acknowledgments; self-signed CA-style leaf certificates; pin/hostname mismatch; and configurations missing certificate files. Capture offers on actual PiKVM/Pi OS release images and compare them with the source findings in [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md). Never mark source inspection as a live TLS compatibility result.

### Text, LED and endpoint tests

Use the full matrix in [TEXT_INPUT.md](TEXT_INPUT.md): actual Unicode output, remote-layout fallback, per-server evidence, modifiers, lock states, pacing, explicit clipboard permission, secrets and partial-delivery cancellation. Verify real text in remote fields as well as wire events. A Fence acknowledgment does not pass a character-insertion test.

Decode QEMU and VMware LED formats separately; cover known/unknown bits, missing initial state, Caps/Num/Scroll changes from another viewer, reconnect invalidation and no feedback loops. Confirm lock-state-dependent typing on a hypervisor guest and input before the guest desktop starts.

URI fixtures include IPv6, explicit port versus display shorthand, hostless/incomplete input, percent escapes, deprecated userinfo, embedded secrets, conflicting fields, unknown security parameters, untrusted fingerprints and profile matching. Ensure raw URIs never leak through parse-error logging. Address tests include IPv4-mapped IPv6, loopback, link-local scopes, IPv6 ULA, CGNAT, documentation/reserved ranges, mixed DNS answers, re-resolution and gateways. A 100.64/10 match must not produce verified-Tailscale status.

## Failure and recovery scenarios

| Injected condition | Expected observable result |
| --- | --- |
| Network loss while a key is down | Interruption, uncertain remote input release, no replay, fresh input state on new attempt |
| App suspended during a credential prompt | Prompt invalidated or explicitly suspended by policy; late answer cannot reach a newer attempt |
| User presses disconnect during retry | Timer canceled, one terminal result, no later connection |
| Connection succeeds briefly then drops repeatedly | Retry budget is not reset on every brief success |
| Server keeps a static image for several minutes | No false “dead connection” solely because pixels are unchanged |
| Peer stops halfway through a huge message | Bounded in-progress deadline and buffer; useful stage error |
| Server sends oversized dimensions/compressed output | Resource failure before uncontrolled allocation; no automatic failure loop |
| UI holds all frame leases | Export backpressure within budget; no mutation of held buffers |
| Renderer skips many presentations | Next presentation receives accumulated damage or a coherent full snapshot |
| Display layout changes during pointer input | Old-generation coordinates rejected or safely remapped under explicit rules |
| Resize times out, then succeeds late | Report uncertainty and reconcile actual layout; avoid blind duplicate request |
| Consumer stops draining critical events | Explicit consumer-overload termination recoverable through the final snapshot |
| Trust changes between attempts | Retry stops for policy/identity review; no automatic downgrade |
| Local permission cannot be diagnosed reliably | Honest transport error with suggestions, not invented permission certainty |
| Future optional channel fails | Desktop continues if protocol boundaries allow safe isolation |
| Text connection fails after some key events | Remaining text canceled, partial/uncertain result, synthetic release best effort, no retry or clipboard duplication |
| Static desktop holds an incremental request | Update-wait measurement, not an inflated network RTT or false disconnection |
| Fence unavailable with ambiguous update correspondence | Latency unavailable/low-confidence rather than fabricated sample |
| Cached image appears before fresh pixels | Does not satisfy first-live-frame milestone or enable stale-target input |

Use a fake clock, deterministic test randomness and scripted transport faults. Production cryptographic randomness remains independent. Simulate latency, bandwidth, loss, reconnect races and network changes without relying exclusively on flaky external services.

## Apple extension acceptance gates

Separate official Apple feature documentation, reference implementation claims, captured evidence and Afar-observed results in the compatibility ledger. Record macOS build, host hardware, advertised security types, trust setup, sharing/session mode, logical/backing geometry, codec profiles and client decoder/provider versions. Test older/Intel hosts for the paths they actually offer; do not infer High Performance parity.

| Area | Required evidence before claiming support |
| --- | --- |
| Type 33 | Successful and failed authentication, invalid SRP proof, changed/untrusted RSA identity, bounded parameters, no unsafe fallback |
| Type 36 | Separate captured/live transcript including failure cases; host without type 30; do not mark complete from shared SRP primitives alone |
| Protected control | Fragmentation across record/payload boundaries, prelude/rekey interleaving, corrupted records, independent directional state, repeated rekey and counter boundaries |
| Encodings 1000/1001/1002/1011 | Independent golden pixel results and malformed cases per advertised decoder; unknown 1011 commands do not reach production advertisement |
| Metadata/input | Cursor-cache lifetime, layout generation, protected key/pointer behavior, focus release, and keyboard layout changes |
| Horizontal scroll | Native-client comparison in actual horizontal scroll views, both directions and axes, modifier/phase behavior, encrypted versus ordinary input paths; unsupported status until reproduced |
| Media | TCP reachable/UDP blocked, SRTP/SRTCP authentication and replay checks, packet loss/reordering, stream changes, reference recovery and bounded queues |
| Codec portability | Exact HEVC profile/chroma/depth and AAC profile support on Windows, macOS, iOS, Linux and the selected Pi; usable fallback or explicit unavailability |
| Audio | Output interruption, unavailable decoder/device, synchronization, mute and privacy behavior without taking down valid video |
| Phone-shaped display | Portrait request accepted, clamped or rejected; real logical/backing geometry; input alignment; small/large modes; host display/session impact |
| Resize with media | Layout announcement, media re-offer where required, new decoder parameters/streams, stale-frame rejection, coherent first frame and canceled/late requests |
| Display lifetime | Clean disconnect, process death, lock/sleep, network loss and reconnect; no assumed removal or duplicate recreation of retained displays |
| OS compatibility | Supported macOS releases/builds and upgrades; missing method/feature never triggers credential replay or unsafe downgrade |

The portrait-display product gate requires a live demonstration of the Mac using the requested or explicitly accepted remote geometry. A stretched/cropped local view does not pass. Test sharing an existing console separately from any supported alternative session; virtual displays do not themselves establish privacy from local observers.

### Every macOS beta

Run regression coverage for **every available macOS beta and release-candidate build**, including minor-version betas and new major versions, with exact build IDs recorded. Deduplicate developer/public releases only when they are the same build. Retain results for superseded builds rather than testing only whichever beta is latest.

Exercise the beta as both an Apple Screen Sharing host and an Afar client where applicable, on Apple silicon and eligible Intel hardware for the supported paths. Proposed turnaround: smoke tests within 48 hours of an available installable build, then the full Apple regression suite before claiming compatibility. This is a development/testing requirement, not a scheduled automation or authorization to upgrade the owner's working Mac.

Smoke coverage includes offered login types (especially disappearance of 30), 33/36 behavior, trust and record activation, first frame, secret/text input with synthetic values, clipboard, cursor/LED/input-source state, virtual portrait display, media/audio, resize and suspend/reconnect. Capture newly observed wire differences in sanitized fixtures and update profile evidence. Keep a stable-macOS control host to separate beta regressions from library changes.

Use isolated test hardware or suitable VMs; virtualization is not a substitute for hardware-required High Performance/codec tests. If a build cannot be tested, show pending/blocked coverage and the missing prerequisite rather than quietly omitting it or marking it supported. A beta failure need not block unaffected stable releases, but is a tracked compatibility issue and blocks claims for that beta.

Include decoder surface pools, reference frames, packet reorder/repair history and audio jitter buffers in the memory budget. Apply shared limits across framebuffer and media paths during transitions; a fallback must not temporarily double allocations without admission checks. A reference project's successful decode is not an Afar performance result.

## Resource and performance contract

Measure time to first usable current-generation frame, initial full-refresh completion and client-acknowledged first presentation, using [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md). Record wall time and interaction-wait time separately. Benchmark cold, saved/trusted-profile and reconnect paths, with successful p50/p95/p99 plus failure/cancellation/timeout rates; include the fast-launch entry point in client-level measurements.

Measure network-to-decode and decode-to-presentation latency separately. Validate matched Fence echo timing with injected delay, and qualify non-Fence request-response measurements for static desktops, spontaneous/continuous updates and multiple outstanding requests. Assert sample age/confidence and unknown states. Measure end-to-end interaction latency only with an instrumented peer; a client socket write cannot supply it. Track CPU, resident memory, allocated buffers, FFI copies, frame age, dropped presentations, control responsiveness and battery/thermal effects.

Provisional starting profiles, to be calibrated on devices:

| Limit | Desktop | Constrained/mobile |
| --- | --- | --- |
| Canonical pixels | 33,177,600 pixels total, enough for two 4K surfaces | 8,294,400 pixels total, one 4K surface |
| Total Afar-owned and exported CPU memory per session | 512 MiB | 128 MiB |
| Pending presentation notifications | One coalesced latest notification | Same |
| Outstanding exported snapshots | Two maximum, subject to remaining memory | One maximum, subject to remaining memory |
| Clipboard text | 1 MiB maximum by default | Same or lower client policy |
| Server names/failure text | 4 KiB maximum by default | Same |

These are proposed limits, not benchmark results or promises that every 4K session fits. Account for decoder workspaces and compressed input as well as canonical and leased frames; fail a proposed allocation that would exceed the remaining budget. Native codec/GPU allocations need separate accounting where they cannot be measured precisely. A process-wide budget must constrain the sum of multiple sessions.

A first implementation must also choose explicit maximum dimensions, compressed-message bytes, rectangle counts, control/input queue lengths, partial-message deadlines and decode-work budgets. Reject configurations whose limits are mutually inconsistent. Do not publish performance targets as achieved until measured on the release device matrix.

## Scripted peer and built-in demo

Reuse the scripted test peer as an optional `demo` facility: a synthetic interactive desktop behind a paired in-process RFB transport. It exercises the normal session, decoder, input and event paths, including a small text field, pointer/cursor interaction, lock indicators, resize and explicitly chosen interruption/reconnect scenarios. It never captures or controls the real computer and opens no listening socket by default. This small synthetic peer is not a general host/server product.

Keep deterministic scenario data separate from fault-injection controls. Tests use a fake clock and assertions; an application demo uses a live clock and the same ordinary public session API. Do not bake a particular demo UI into Afar. Clients decide how to launch it and must show that it is a local demo, not a trusted remote computer.

Use a distinct demo identity/transport flag that cannot grant trust to a network endpoint. Production pin/auth policy must never inherit a demo bypass. Consumer demos reject real credential imports and secret-typing operations; secret tests use synthetic canaries in the dedicated test harness. Clipboard operations affect only synthetic demo state unless a client separately requests real local clipboard access. Reset erases demo state and leaves user profiles untouched.

Ship only safe demo scenarios in application builds. Malformed/fuzz/failure fixtures and diagnostic payload capture stay in test tooling or explicit developer features. The demo adds no telemetry, downloads, shell execution or arbitrary remote resource access. It is useful for onboarding and UI testing, but cannot replace independent server interoperability or real-device performance measurements.

## Delivery gates

**Gate 1 — contracts and feasibility.** Choose license, minimum OS versions, compiler policy, Pi baseline and exact lower-level dependencies. Include visionOS device/simulator cross-build and dependency feasibility. Validate Swift/native bindings and ownership, text/secret contracts, URI helpers and measurement semantics. Review the common API against base RFB, the first-major-extension Apple control/media/display requirements, and later RDP scenarios. Keep owning the engine as a fixed requirement.

**Gate 2 — owned RFB engine.** Implement incremental parsing, state machines, secure method selection, core encodings and canonical surfaces, plus text planning, LED state and negotiated Fence health support. Keep a headless harness with a reusable safe demo scenario. Golden tests, fuzzing, secret-handling and bounded-memory tests pass before broad client integration.

**Gate 3 — usable native integration.** Prove at least one desktop client and a real iOS device can render, authenticate, cancel and reconnect correctly. These are minimal integration harnesses, not prescribed product UI. Exercise all requested OS build targets early.

**Gate 4 — supported VNC release.** Complete the selected server matrix including PiKVM/Pi OS, hardware Pi testing, the chosen visionOS support matrix, safe encrypted route, error contract, redacted diagnostics, text/secret/clipboard policies, quick-check-in benchmarks, lifecycle and FFI failure tests. Publish a compatibility ledger, macOS-beta coverage and known limitations. Buildability is not a substitute for device testing.

**Gate 5 — first major extension: Apple.** Follow the staged plan in [APPLE.md](APPLE.md): modern authentication and protected control/input, phone-shaped virtual-display feasibility, independently verified vendor codecs, then High Performance media/audio and interoperability hardening. Research type 36 and horizontal scroll early; incomplete evidence remains visible instead of blocking unrelated proven capabilities or being presented as support.

**Gate 6 — eventual owned RDP engine.** Preserve the existing RDP architecture and test scope, following the Apple expansion. This is an intended later protocol, not a forbidden feature. Hosting requires its own scope and release matrix. Do not estimate RDP or full hosting as a small extension to a VNC viewer.

Before declaring a stable API, prove that a consumer can build a native app without understanding wire formats, reproducing retry/authentication policy, or decoding protocol rectangles itself.
