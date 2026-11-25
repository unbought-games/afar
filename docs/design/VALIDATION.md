# Validating each Afar increment

Use the [build order](README.md#what-order-to-build-this-in) to select one app outcome. For each increment:

1. Exercise the feature from its normal entry point in the Afar app. Record the client build/device, host configuration, action and observed result. For a performance change, compare before and after on the same setup.
2. Add a repeatable check for that result and its relevant failure paths. The existing Swift tests cover x11vnc and simulated Apple type 30 login. Keep those passing as paths migrate, and verify new support against the real peer before claiming it.
3. Apply the security, resource and lifecycle checks below to the behavior the increment exposes. Update the ledger with its tested scope and limitations. Use that build to decide what to tackle next.

## Pocket recovery on iOS

November 24, 2026. The iPhone and iPad app defaults to keeping the authenticated session when backgrounded. Settings also offers immediate disconnect and one- or five-minute limits. Rust applies an opted-in limit only when the scene enters the background. Focus loss, screen geometry changes and path notifications do not start that deadline. If iOS suspends the process, Rust checks elapsed time again on return. The OS or peer can independently end the transport. [Apple background execution](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)

The following are individual debug-build observations on iOS 26.5 simulators. Times run from acceptance of the connect or return operation to the renderer’s presentation acknowledgment. Prompt time includes XCTest interaction. The simulator observes the frame in the Core Animation presentation tree. The physical build uses the Metal drawable’s presented handler.

| Client and host | Visit | Elapsed | In login prompt |
| --- | --- | ---: | ---: |
| iPhone 17 Pro, loopback type 30 framebuffer | Cold | 2,895 ms | 2,314 ms |
| Same, Home and return | Existing session | 29 ms | 0 ms |
| Same, fixture closed TCP after Escape | Reconnected | 1,621 ms | 1,178 ms |
| iPhone 17 Pro, loopback four-strip HEVC | Cold | 13,902 ms | 2,382 ms |
| Same, Home and return | Existing session | 294 ms | 0 ms |
| iPad Pro 11-inch (M5), physical Mac mini Mac16,10 on macOS 26.3.1 over Tailscale, High Performance | Cold | 10,250 ms | 2,487 ms |
| Same, Home and return | Existing session | 362 ms | 0 ms |
| Same, 52 seconds in background with Mini display asleep | Existing control session, restarted video | 6,579 ms | 0 ms |

On the long visit, the Mini logged display sleep at 23:50:01 EST, a blocked capture at 23:50:16, display wake at 23:50:28 and media configuration at 23:50:33. Afar acknowledged presentation at 23:50:35. A wake and keyframe request alone had failed the preceding run. Afar can now negotiate fresh media keys on the authenticated control channel and continues accepting the original media until replacement packets authenticate. A single-stream fixture that withheld UDP for 27 seconds subsequently delivered the input-triggered green screen using its original keys.

The framebuffer test compares the displayed pixels, sends input after return, forces a closed socket and explicitly signs in again. The protected-media fixture changes color when it receives a pointer press. The real Mini independently recorded pointer movement after the iPad resumed. The Standard display-sleep fixture exercises wake on the same socket followed by a persistent outage. Rust tests exercise a held key and button, offline retry and cancellation, incomplete messages across suspension, late presentation acknowledgments and changed authentication offers.

Run the Standard fixtures with `e2e/test.sh`. For protected media, point `TEST_RUNNER_AFAR_MEDIA_FIXTURE_PORT` at `e2e/apple_media_fixture.py` and run `DesktopConnectionTests/testHighPerformanceVideo`. Pair the fixture’s `--pause-on-click` with `TEST_RUNNER_AFAR_MEDIA_PAUSE_ON_CLICK=1` to interrupt video while keeping TCP open. Pair `--block-video` with `TEST_RUNNER_AFAR_BLOCKED_VIDEO_PORT` for the cancelable initial wait. The selected-Mac test accepts `TEST_RUNNER_AFAR_BACKGROUND_SECONDS` to extend the Home interval. The `presentation` log category contains visit type, elapsed time, time in prompts and time to a coherent desktop, without endpoint or account identifiers.

Physical iPhone lock/unlock and a physical Wi-Fi outage on this build remain pending.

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

### Verified Linux desktop fixture

On November 23, 2026, the Alpine 3.22.8 arm64 container ran x11vnc
0.9.17-r0 with LibVNCServer 0.9.15-r0 and a 1024×768 Xvfb display.
The loopback endpoint advertised RFB 3.8 and security type 2 as its sole
offer. Rust authenticated directly, rendered Raw pixels, rejected an incorrect
password, and maintained a simultaneous type 30 session on a separate socket.
The native Mac client on macOS 26.6.2 exercised typing, drag, right-click,
scroll and view-only access. The iPhone Duo simulator on iOS 27.2 exercised
typing, drag and two-finger right-click through the same password-only endpoint.
The [fixture instructions](../../README.md#local-interactive-desktop) include a
Rust-only check.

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

Set explicit limits as each path reaches the app. Bound dimensions, rectangle counts, partial-message deadlines and decode work with the first framebuffer path. Bound compressed input and input queues when their respective capabilities land. Reject configurations whose limits are mutually inconsistent. Do not publish performance targets as achieved until measured on the release device matrix.

## Scripted peer and built-in demo

Reuse the scripted test peer as an optional `demo` facility: a synthetic interactive desktop behind a paired in-process RFB transport. It exercises the normal session, decoder, input and event paths, including a small text field, pointer/cursor interaction, lock indicators, resize and explicitly chosen interruption/reconnect scenarios. It never captures or controls the real computer and opens no listening socket by default. This small synthetic peer is not a general host/server product.

Keep deterministic scenario data separate from fault-injection controls. Tests use a fake clock and assertions; an application demo uses a live clock and the same ordinary public session API. Do not bake a particular demo UI into Afar. Clients decide how to launch it and must show that it is a local demo, not a trusted remote computer.

Use a distinct demo identity/transport flag that cannot grant trust to a network endpoint. Production pin/auth policy must never inherit a demo bypass. Consumer demos reject real credential imports and secret-typing operations; secret tests use synthetic canaries in the dedicated test harness. Clipboard operations affect only synthetic demo state unless a client separately requests real local clipboard access. Reset erases demo state and leaves user profiles untouched.

Ship only safe demo scenarios in application builds. Malformed/fuzz/failure fixtures and diagnostic payload capture stay in test tooling or explicit developer features. The demo adds no telemetry, downloads, shell execution or arbitrary remote resource access. It is useful for onboarding and UI testing, but cannot replace independent server interoperability or real-device performance measurements.
